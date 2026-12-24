#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Standalone debug build for Aphelion Kernel. By default, runs the compile
# gate with the lab instrumentation fragment. --diagnostics adds the field
# tracing and watchdog options. No MT6897 modules are embedded or packaged;
# this script never flashes or publishes anything.

set -euo pipefail

SRCTREE="$(cd "$(dirname "$0")/.." && pwd -P)"
OUT="${OUT:-}"
DEFCONFIG="${DEFCONFIG:-aphelion_defconfig}"
DEBUG_FRAGMENT="${DEBUG_FRAGMENT:-${SRCTREE}/arch/arm64/configs/aphelion_debug.config}"
LOCALVERSION="${LOCALVERSION:-+}"
JOBS="${JOBS:-$(nproc)}"
CC_OVERRIDE="${CC:-}"
CLEAN=0
DIAGNOSTICS=0
KCSAN=0
CONFIG_ONLY=0

while [[ $# -gt 0 ]]; do
	case "$1" in
		--out) OUT="$2"; shift 2 ;;
		--clean) CLEAN=1; shift ;;
		--diagnostics) DIAGNOSTICS=1; shift ;;
		--kcsan) KCSAN=1; shift ;;
		--config-only) CONFIG_ONLY=1; shift ;;
		*) echo "Unknown arg: $1" >&2; exit 2 ;;
	esac
done

profile=debug
fragments=()
if [[ "${DIAGNOSTICS}" -eq 1 ]]; then
	profile+=-diagnostics
	fragments+=("${SRCTREE}/arch/arm64/configs/aphelion_diagnostics.config")
fi
fragments+=("${DEBUG_FRAGMENT}")
if [[ "${KCSAN}" -eq 1 ]]; then
	profile+=-kcsan
	fragments+=("${SRCTREE}/arch/arm64/configs/aphelion_kcsan.config")
fi
OUT="${OUT:-${SRCTREE}/out-${profile}}"

if [[ ! -f "${SRCTREE}/arch/arm64/configs/${DEFCONFIG}" ]]; then
	echo "ERROR: defconfig not found: ${SRCTREE}/arch/arm64/configs/${DEFCONFIG}" >&2
	exit 1
fi
if [[ ! -f "${DEBUG_FRAGMENT}" ]]; then
	echo "ERROR: debug config fragment not found: ${DEBUG_FRAGMENT}" >&2
	exit 1
fi

# Prefer explicit LLVM_BIN or locally installed Neutron Clang if clang is not already in PATH
if [[ -z "${LLVM_BIN:-}" ]] && ! command -v clang >/dev/null 2>&1 && [[ -x "${HOME}/toolchains/neutron-clang/bin/clang" ]]; then
	LLVM_BIN="${HOME}/toolchains/neutron-clang/bin"
fi
if [[ -n "${LLVM_BIN:-}" ]]; then
	export PATH="${LLVM_BIN}:${PATH}"
fi

if [[ -z "${KBUILD_BUILD_TIMESTAMP:-}" ]] && git -C "${SRCTREE}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	commit_epoch="$(git -C "${SRCTREE}" log -1 --format=%ct)"
	KBUILD_BUILD_TIMESTAMP="$(TZ=UTC LC_ALL=C date -d "@${commit_epoch}" '+%a %b %d %H:%M:%S UTC %Y')"
	export KBUILD_BUILD_TIMESTAMP
fi

if [[ "${CLEAN}" -eq 1 ]]; then
	rm -rf "${OUT}"
fi
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd -P)"

MAKE_COMMON=(make -C "${SRCTREE}" O="${OUT}" ARCH=arm64 LLVM=1 LOCALVERSION="${LOCALVERSION}" -j"${JOBS}")
if [[ -n "${CC_OVERRIDE}" ]]; then
	MAKE_COMMON+=(CC="${CC_OVERRIDE}")
fi

echo "=== Aphelion Debug Config Compile Gate ==="
echo "  SRCTREE:  ${SRCTREE}"
echo "  OUT:      ${OUT}"
echo "  DEFCONFIG: ${DEFCONFIG}"
printf '  FRAGMENT: %s\n' "${fragments[@]}"
echo "  JOBS:     ${JOBS}"

"${MAKE_COMMON[@]}" "${DEFCONFIG}"
(
	cd "${SRCTREE}"
	scripts/kconfig/merge_config.sh -m -O "${OUT}" "${OUT}/.config" "${fragments[@]}"
)
"${MAKE_COMMON[@]}" olddefconfig
"${MAKE_COMMON[@]}" syncconfig >/dev/null

cfg="${OUT}/.config"
awk -f "${SRCTREE}/scripts/verify_config_fragments.awk" "${cfg}" "${fragments[@]}"
if ! grep -Fqx 'CONFIG_LOCKDEP=y' "${cfg}"; then
	echo 'ERROR: debug config invariant missing: CONFIG_LOCKDEP=y' >&2
	exit 1
fi

if [[ "${CONFIG_ONLY}" -eq 1 ]]; then
	echo "Configured ${cfg}; no kernel built."
	exit 0
fi

start=$(date +%s)
"${MAKE_COMMON[@]}" Image
img="${OUT}/arch/arm64/boot/Image"
if [[ ! -f "${img}" ]]; then
	echo "ERROR: expected debug kernel image not produced: ${img}" >&2
	exit 1
fi
printf "Debug Image = %d bytes (%.2f MiB) in %ds\n" \
	"$(stat -c%s "${img}")" \
	"$(awk -v sz="$(stat -c%s "${img}")" 'BEGIN{printf "%.2f", sz/1048576}')" \
	"$(( $(date +%s) - start ))"
echo "=== Debug config compile gate PASS ==="