#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Compile-only debug gate for Aphelion Kernel.
#
# Merges arch/arm64/configs/aphelion_debug.config on top of
# aphelion_defconfig (KASAN generic, UBSAN, PROVE_LOCKING/lockdep,
# KUNIT + KUNIT_TEST), verifies the resulting config invariants and
# builds a standalone arm64 Image. It does not embed or package the 6
# MT6897 native modules and never flashes or publishes anything.

set -euo pipefail

SRCTREE="$(cd "$(dirname "$0")/.." && pwd -P)"
OUT="${OUT:-${SRCTREE}/out-debug}"
DEFCONFIG="${DEFCONFIG:-aphelion_defconfig}"
DEBUG_FRAGMENT="${DEBUG_FRAGMENT:-${SRCTREE}/arch/arm64/configs/aphelion_debug.config}"
LOCALVERSION="${LOCALVERSION:-+}"
JOBS="${JOBS:-$(nproc)}"
CC_OVERRIDE="${CC:-}"
CLEAN=0

while [[ $# -gt 0 ]]; do
	case "$1" in
		--out) OUT="$2"; shift 2 ;;
		--clean) CLEAN=1; shift ;;
		*) echo "Unknown arg: $1" >&2; exit 2 ;;
	esac
done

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
echo "  FRAGMENT: ${DEBUG_FRAGMENT}"
echo "  JOBS:     ${JOBS}"

"${MAKE_COMMON[@]}" "${DEFCONFIG}"
(
	cd "${SRCTREE}"
	scripts/kconfig/merge_config.sh -m -O "${OUT}" "${OUT}/.config" "${DEBUG_FRAGMENT}"
)
"${MAKE_COMMON[@]}" olddefconfig
"${MAKE_COMMON[@]}" syncconfig >/dev/null

cfg="${OUT}/.config"
for req in \
	'CONFIG_KASAN=y' \
	'CONFIG_KASAN_GENERIC=y' \
	'# CONFIG_KASAN_HW_TAGS is not set' \
	'CONFIG_UBSAN=y' \
	'CONFIG_UBSAN_SANITIZE_ALL=y' \
	'CONFIG_PROVE_LOCKING=y' \
	'CONFIG_LOCKDEP=y' \
	'CONFIG_DEBUG_LOCK_ALLOC=y' \
	'CONFIG_KUNIT=y' \
	'CONFIG_KUNIT_TEST=y'; do
	if ! grep -Fqx "${req}" "${cfg}"; then
		echo "ERROR: debug config invariant missing: ${req}" >&2
		exit 1
	fi
done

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