#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Reproducible 3-pass Kbuild workflow for Aphelion MT6897 native-embedded
# performance stack modules (boot.img-only, zero vendor_boot/vendor_dlkm edits).
#
# Self-contained: uses vendored MTK headers in drivers/misc/aphelion_mtk/mtk_headers,
# pre-extracted vendor symbols in drivers/misc/aphelion_mtk/vendor_mt6897.symvers,
# and stock ABI manifest in drivers/misc/aphelion_mtk/stock_mt6897_abi.json.
#
# Pass 1: Build base vmlinux + Module.symvers with CONFIG_APHELION_NATIVE_MODS=y
#         and CONFIG_APHELION_NATIVE_MODS_DIR="" (empty table).
# Pass 2: Compile the selected MT6897 modules out-of-tree against Pass 1,
#         audit against stock Lenovo 6.1.138 ABI (kCFI + consumed exports + import_ns),
#         strip debug info, sign with the kernel build key, and zstd-19 compress.
# Pass 3: Re-link vmlinux + Image (and optional Image.gz) with
#         CONFIG_APHELION_NATIVE_MODS_DIR set to the staged .ko.zst directory.

set -euo pipefail

SRCTREE="$(cd "$(dirname "$0")/.." && pwd -P)"
MTK_SRC="${SRCTREE}/drivers/misc/aphelion_mtk"

OUT="${OUT:-}"
STOCK_MODS="${STOCK_MODS:-}"
DEVICE_MODULES_PATH="${DEVICE_MODULES_PATH:-${MTK_SRC}/mtk_headers}"
VENDOR_SYMVERS="${VENDOR_SYMVERS:-${MTK_SRC}/vendor_mt6897.symvers}"
ABI_MANIFEST="${ABI_MANIFEST:-${MTK_SRC}/stock_mt6897_abi.json}"
DEFCONFIG="${DEFCONFIG:-aphelion_defconfig}"
LOCALVERSION="${LOCALVERSION:-+}"
JOBS="${JOBS:-$(nproc)}"
CC_OVERRIDE="${CC:-}"
PASS3_TARGET="${PASS3_TARGET:-Image}"
SKIP_PASS1=0
SKIP_PASS3=0
DIAGNOSTICS=0
CONFIG_ONLY=0

while [[ $# -gt 0 ]]; do
	case "$1" in
		--skip-pass1) SKIP_PASS1=1; shift ;;
		--skip-pass3) SKIP_PASS3=1; shift ;;
		--diagnostics) DIAGNOSTICS=1; shift ;;
		--config-only) CONFIG_ONLY=1; shift ;;
		--out) OUT="$2"; shift 2 ;;
		--target) PASS3_TARGET="$2"; shift 2 ;;
		*) echo "Unknown arg: $1" >&2; exit 2 ;;
	esac
done

if [[ "${SKIP_PASS1}" -eq 1 && ( "${DIAGNOSTICS}" -eq 1 || "${CONFIG_ONLY}" -eq 1 ) ]]; then
	echo "ERROR: --skip-pass1 cannot be combined with --diagnostics or --config-only" >&2
	exit 2
fi

if [[ "${DIAGNOSTICS}" -eq 1 ]]; then
	OUT="${OUT:-${SRCTREE}/out-diagnostics-native}"
else
	OUT="${OUT:-${SRCTREE}/out}"
fi

# Do not let pass 1 or --skip-pass1 mix release and diagnostic outputs.
profile_marker="${OUT}/.aphelion-diagnostics"
if [[ "${DIAGNOSTICS}" -eq 1 ]]; then
	if [[ -e "${OUT}/.config" && ! -f "${profile_marker}" ]]; then
		echo "ERROR: --diagnostics requires a separate output directory" >&2
		exit 2
	fi
elif [[ -f "${profile_marker}" ]]; then
	echo "ERROR: ${OUT} is for --diagnostics builds; choose a different OUT" >&2
	exit 2
fi

STAGE_DIR="${OUT}/native_mods"
SYMVERS_DIR="${OUT}/vendor_symvers"
TARGETS="cpufreq_sugov_ext,cpufreq_bouncing,cpuqos_v3,scheduler,lenovohyperSched,\
mtk_core_ctl,powerhal_cpu_ctrl,mtk_perf_common,touch_boost,mtk_cm_mgr,mtk_cm_mgr_mt6897,\
mtk_qos,mtk_gpu_hal,mtk_gpu_qos,ged,mali_kbase_mt6897_r44,mtk_fpsgo,fpsgo,frs,nt36532"
IFS=, read -r -a NATIVE_TARGETS <<< "${TARGETS}"

# Prefer explicit LLVM_BIN or locally installed Neutron Clang if clang is not already in PATH
if [[ -z "${LLVM_BIN:-}" ]] && ! command -v clang >/dev/null 2>&1 && [[ -x "${HOME}/toolchains/neutron-clang/bin/clang" ]]; then
	LLVM_BIN="${HOME}/toolchains/neutron-clang/bin"
fi
if [[ -n "${LLVM_BIN:-}" ]]; then
	export PATH="${LLVM_BIN}:${PATH}"
fi

MAKE_COMMON=(make -C "${SRCTREE}" O="${OUT}" ARCH=arm64 LLVM=1 LOCALVERSION="${LOCALVERSION}" -j"${JOBS}")
if [[ -n "${CC_OVERRIDE}" ]]; then
	MAKE_COMMON+=(CC="${CC_OVERRIDE}")
fi
if [[ -n "${THINLTO_CACHE_DIR:-}" ]]; then
	mkdir -p "${THINLTO_CACHE_DIR}"
	MAKE_COMMON+=(THINLTO_CACHE_DIR="${THINLTO_CACHE_DIR}")
fi

echo "=== Aphelion MT6897 Native 3-Pass Build ==="
echo "  SRCTREE: ${SRCTREE}"
echo "  OUT:     ${OUT}"
echo "  HEADERS: ${DEVICE_MODULES_PATH}"
echo "  SYMVERS: ${VENDOR_SYMVERS}"
echo "  JOBS:    ${JOBS}"

# ---------------------------------------------------------------------------
# Pass 1: build base vmlinux.o + vmlinux.symvers + certs/signing_key.{pem,x509}
#         (skips Pass-1 final vmlinux/BTF link and unused in-tree .ko builds)
# ---------------------------------------------------------------------------
if [[ "${SKIP_PASS1}" -eq 0 ]]; then
	p1_start=$(date +%s)
	echo ">>> [Pass 1] Configuring and building base vmlinux.o + Module.symvers..."
	mkdir -p "${OUT}"
	if [[ "${DIAGNOSTICS}" -eq 1 ]]; then
		# Start from the base every time so removing an option from the
		# diagnostics fragment also removes it from the effective config.
		touch "${profile_marker}"
		"${MAKE_COMMON[@]}" "${DEFCONFIG}"
		"${MAKE_COMMON[@]}" aphelion_diagnostics.config
	elif [[ ! -f "${OUT}/.config" || "${SRCTREE}/arch/arm64/configs/${DEFCONFIG}" -nt "${OUT}/.config" ]]; then
		"${MAKE_COMMON[@]}" "${DEFCONFIG}"
	fi
	"${SRCTREE}/scripts/config" --file "${OUT}/.config" \
		--enable CONFIG_APHELION_NATIVE_MODS \
		--set-str CONFIG_APHELION_NATIVE_MODS_DIR ""
	"${MAKE_COMMON[@]}" olddefconfig
	if [[ "${DIAGNOSTICS}" -eq 1 ]]; then
		awk -f "${SRCTREE}/scripts/verify_config_fragments.awk" \
			"${OUT}/.config" "${SRCTREE}/arch/arm64/configs/aphelion_diagnostics.config"
	fi
	if [[ "${CONFIG_ONLY}" -eq 1 ]]; then
		echo "Configured ${OUT}/.config; no kernel or modules built."
		exit 0
	fi
	"${MAKE_COMMON[@]}" modules_prepare
	"${MAKE_COMMON[@]}" vmlinux_o modpost
	if [[ -f "${OUT}/vmlinux.symvers" ]]; then
		cp -f "${OUT}/vmlinux.symvers" "${OUT}/Module.symvers"
	fi
	echo ">>> [Pass 1] Done in $(( $(date +%s) - p1_start ))s"
fi

if [[ ! -f "${OUT}/Module.symvers" ]]; then
	echo "ERROR: ${OUT}/Module.symvers missing after Pass 1" >&2
	exit 1
fi

# Resolve relative OUT to absolute path for Kbuild M= and CONFIG_APHELION_NATIVE_MODS_DIR
OUT="$(cd "${OUT}" && pwd -P)"
STAGE_DIR="${OUT}/native_mods"
SYMVERS_DIR="${OUT}/vendor_symvers"
MAKE_COMMON=(make -C "${SRCTREE}" O="${OUT}" ARCH=arm64 LLVM=1 LOCALVERSION="${LOCALVERSION}" -j"${JOBS}")
if [[ -n "${CC_OVERRIDE}" ]]; then
	MAKE_COMMON+=(CC="${CC_OVERRIDE}")
fi
if [[ -n "${THINLTO_CACHE_DIR:-}" ]]; then
	mkdir -p "${THINLTO_CACHE_DIR}"
	MAKE_COMMON+=(THINLTO_CACHE_DIR="${THINLTO_CACHE_DIR}")
fi

# ---------------------------------------------------------------------------
# Pass 2: build the selected MT6897 replacement modules in dependency order
# ---------------------------------------------------------------------------
p2_start=$(date +%s)
echo ">>> [Pass 2] Building ${#NATIVE_TARGETS[@]} MT6897 native modules..."
rm -rf "${STAGE_DIR}" "${SYMVERS_DIR}"
mkdir -p "${STAGE_DIR}" "${SYMVERS_DIR}"

if [[ -n "${STOCK_MODS}" && -d "${STOCK_MODS}" ]]; then
	python3 "${SRCTREE}/scripts/extract_vendor_symvers.py" \
		--mod-dir "${STOCK_MODS}" \
		--kernel-symvers "${OUT}/Module.symvers" \
		--stock-targets "${TARGETS}" \
		--exclude "${TARGETS}" \
		--out "${SYMVERS_DIR}/base_vendor.symvers"
elif [[ -f "${VENDOR_SYMVERS}" ]]; then
	# Exclude replaced modules so newly built Module.symvers supply authoritative exports.
	awk -v ex=",${TARGETS}," 'NF>=3 && index(ex, ","$3",")==0' \
		"${VENDOR_SYMVERS}" > "${SYMVERS_DIR}/base_vendor.symvers"
else
	echo "ERROR: neither STOCK_MODS nor ${VENDOR_SYMVERS} available" >&2
	exit 1
fi

build_and_stage() {
	local modname="$1"
	local mdir="$2"
	local symvers="$3"
	shift 3

	case ",${TARGETS}," in
		*",${modname},"*) ;;
		*) echo "  -> Skipping ${modname} (not in TARGETS)"; return 0 ;;
	esac

	echo "  -> Building ${modname} from ${mdir}..."
	local bdir="${OUT}/modbuild/${modname}"
	rm -rf "${bdir}"
	mkdir -p "$(dirname "${bdir}")"
	cp -a "${mdir}" "${bdir}"

	# Stock Android GKI 6.1 builds vendor modules with CONFIG_INIT_STACK_ALL_ZERO=y
	# (-ftrivial-auto-var-init=zero). Enforce the same zero-init for all out-of-tree
	# MTK/Novatek modules even when aphelion_defconfig sets CONFIG_INIT_STACK_NONE=y.
	"${MAKE_COMMON[@]}" \
		M="${bdir}" \
		DEVICE_MODULES_PATH="${DEVICE_MODULES_PATH}" \
		KBUILD_EXTRA_SYMBOLS="${symvers}" \
		KCFLAGS="${KCFLAGS:+${KCFLAGS} }-ftrivial-auto-var-init=zero" \
		"$@" \
		modules

	local ko="${bdir}/${modname}.ko"
	if [[ ! -f "${ko}" ]]; then
		echo "ERROR: expected ${ko} not produced" >&2
		exit 1
	fi

	# Append newly built exports to cumulative symvers for downstream targets.
	if [[ -f "${bdir}/Module.symvers" ]]; then
		cat "${bdir}/Module.symvers" >> "${SYMVERS_DIR}/cumulative.symvers"
	fi

	# Audit against stock Lenovo 6.1.138 .ko or checked-in ABI manifest
	if [[ -n "${STOCK_MODS}" && -f "${STOCK_MODS}/${modname}.ko" ]]; then
		python3 "${SRCTREE}/scripts/audit_native_mod.py" \
			--stock "${STOCK_MODS}/${modname}.ko" \
			--mod-dir "${STOCK_MODS}" \
			--built "${ko}"
	else
		python3 "${SRCTREE}/scripts/audit_native_mod.py" \
			--manifest "${ABI_MANIFEST}" \
			--target "${modname}" \
			--built "${ko}"
	fi

	# Strip debug info, sign with the configured kernel build key, and compress zstd-19
	local stripped="${STAGE_DIR}/${modname}.ko"
	cp "${ko}" "${stripped}"
	llvm-strip --strip-debug "${stripped}"
	local sig_key sig_cert sig_hash
	sig_key="$(sed -n 's/^CONFIG_MODULE_SIG_KEY="\(.*\)"/\1/p' "${OUT}/.config" | head -n 1)"
	sig_key="${sig_key:-certs/signing_key.pem}"
	if [[ "${sig_key}" != /* && "${sig_key}" != pkcs11:* ]]; then
		if [[ -f "${SRCTREE}/${sig_key}" ]]; then
			sig_key="${SRCTREE}/${sig_key}"
		else
			sig_key="${OUT}/${sig_key}"
		fi
	fi
	sig_cert="${OUT}/certs/signing_key.x509"
	if [[ "${sig_key}" == pkcs11:* ]]; then
		echo "ERROR: PKCS#11 CONFIG_MODULE_SIG_KEY is not supported by this build script" >&2
		exit 1
	fi
	if [[ ! -x "${OUT}/scripts/sign-file" || ! -f "${sig_key}" || ! -f "${sig_cert}" ]]; then
		echo "ERROR: module signing artifacts missing (key=${sig_key}, cert=${sig_cert}, sign-file=${OUT}/scripts/sign-file)" >&2
		exit 1
	fi
	sig_hash="$(sed -n 's/^CONFIG_MODULE_SIG_HASH="\(.*\)"/\1/p' "${OUT}/.config" | head -n 1)"
	sig_hash="${sig_hash:-sha1}"
	"${OUT}/scripts/sign-file" "${sig_hash}" \
		"${sig_key}" \
		"${sig_cert}" \
		"${stripped}"
	stat -c%s "${stripped}" > "${STAGE_DIR}/${modname}.ko.size"
	zstd -19 -f -q "${stripped}" -o "${STAGE_DIR}/${modname}.ko.zst"
	rm -f "${stripped}"
	printf "     staged %s.ko.zst: raw=%s B, zstd=%s B\n" \
		"${modname}" "$(cat "${STAGE_DIR}/${modname}.ko.size")" "$(stat -c%s "${STAGE_DIR}/${modname}.ko.zst")"
}

cp "${SYMVERS_DIR}/base_vendor.symvers" "${SYMVERS_DIR}/cumulative.symvers"

# 1. cpufreq_sugov_ext.ko
build_and_stage cpufreq_sugov_ext "${MTK_SRC}/sched" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_CPUFREQ_SUGOV_EXT=m \
	CONFIG_MTK_SCHEDULER=n \
	CONFIG_MTK_CORE_CTL=n \
	CONFIG_MTK_GEARLESS_SUPPORT=y \
	CONFIG_MTK_OPP_CAP_INFO=y \
	CONFIG_MTK_OPP_MIN=y \
	CONFIG_MTK_SCHED_FAST_LOAD_TRACKING=y \
	CONFIG_MTK_SCHED_GROUP_AWARE=y \
	CONFIG_NONLINEAR_FREQ_CTL=y \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_NONLINEAR_FREQ_CTL=1 -DCONFIG_MTK_CPUFREQ_SUGOV_EXT_MODULE=1 -DCONFIG_MTK_SCHEDULER_MODULE=1 -DCONFIG_MTK_GEARLESS_SUPPORT=1 -DCONFIG_MTK_OPP_CAP_INFO=1 -DCONFIG_MTK_OPP_MIN=1 -DCONFIG_MTK_SCHED_FAST_LOAD_TRACKING=1 -DCONFIG_MTK_SCHED_GROUP_AWARE=1 -DCONFIG_MTK_THERMAL_INTERFACE_MODULE=1"

# 1b. cpuqos_v3.ko (depends on mtk_slbc; required by scheduler)
build_and_stage cpuqos_v3 "${MTK_SRC}/cpuqos_v3" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_CPUQOS_V3=m \
	SCHED_SRC="${MTK_SRC}/sched" \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_MTK_CPUQOS_V3_MODULE=1"

# 2c-2. cpufreq_bouncing.ko (standalone clean-room anti-bounce limiter)
build_and_stage cpufreq_bouncing "${MTK_SRC}/cpufreq_bouncing" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_CPUFREQ_BOUNCING=m

# 2c-3. powerhal_cpu_ctrl.ko (clean-room ADPF + freq_qos + DSU sport mode bridge)
build_and_stage powerhal_cpu_ctrl "${MTK_SRC}/powerhal_cpu_ctrl" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_POWERHAL_CPU_CTRL=m

# 2. scheduler.ko (depends on cpufreq_sugov_ext, cpuqos_v3)
build_and_stage scheduler "${MTK_SRC}/sched" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_SCHEDULER=m \
	CONFIG_MTK_CPUFREQ_SUGOV_EXT=n \
	CONFIG_MTK_CORE_CTL=n \
	CONFIG_MTK_EAS=y \
	CONFIG_MTK_CORE_PAUSE=y \
	CONFIG_MTK_GEARLESS_SUPPORT=y \
	CONFIG_MTK_LEAKAGE_AWARE_TEMP=y \
	CONFIG_MTK_NEWIDLE_BALANCE=y \
	CONFIG_MTK_OPP_CAP_INFO=y \
	CONFIG_MTK_OPP_MIN=y \
	CONFIG_MTK_SCHED_BIG_TASK_ROTATE=y \
	CONFIG_MTK_SCHED_FAST_LOAD_TRACKING=y \
	CONFIG_MTK_SCHED_GROUP_AWARE=y \
	CONFIG_MTK_SCHED_UPDOWN_MIGRATE=y \
	CONFIG_MTK_SCHED_VIP_TASK=y \
	CONFIG_MTK_THERMAL_AWARE_SCHEDULING=y \
	CONFIG_NONLINEAR_FREQ_CTL=y \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_NONLINEAR_FREQ_CTL=1 -DCONFIG_MTK_SCHEDULER_MODULE=1 -DCONFIG_MTK_CPUFREQ_SUGOV_EXT_MODULE=1 -DCONFIG_MTK_EAS=1 -DCONFIG_MTK_CORE_PAUSE=1 -DCONFIG_MTK_GEARLESS_SUPPORT=1 -DCONFIG_MTK_LEAKAGE_AWARE_TEMP=1 -DCONFIG_MTK_NEWIDLE_BALANCE=1 -DCONFIG_MTK_OPP_CAP_INFO=1 -DCONFIG_MTK_OPP_MIN=1 -DCONFIG_MTK_SCHED_BIG_TASK_ROTATE=1 -DCONFIG_MTK_SCHED_FAST_LOAD_TRACKING=1 -DCONFIG_MTK_SCHED_GROUP_AWARE=1 -DCONFIG_MTK_SCHED_UPDOWN_MIGRATE=1 -DCONFIG_MTK_SCHED_VIP_TASK=1 -DCONFIG_MTK_THERMAL_AWARE_SCHEDULING=1 -DCONFIG_MTK_THERMAL_INTERFACE_MODULE=1"

# 2a-2. lenovohyperSched.ko (clean-room UX scheduler arbiter, yields fair picker to scheduler.ko)
build_and_stage lenovohyperSched "${MTK_SRC}/lenovo_hypersched" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_LENOVO_HYPER_SCHED=m

# 2b. mtk_core_ctl.ko (depends on cpufreq_sugov_ext, scheduler, thermal_interface)
build_and_stage mtk_core_ctl "${MTK_SRC}/sched" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_CORE_CTL=m \
	CONFIG_MTK_SCHEDULER=n \
	CONFIG_MTK_CPUFREQ_SUGOV_EXT=n \
	CONFIG_MTK_CORE_PAUSE=y \
	CONFIG_MTK_GEARLESS_SUPPORT=y \
	CONFIG_MTK_OPP_CAP_INFO=y \
	CONFIG_MTK_OPP_MIN=y \
	CONFIG_MTK_SCHED_VIP_TASK=y \
	CONFIG_NONLINEAR_FREQ_CTL=y \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_NONLINEAR_FREQ_CTL=1 -DCONFIG_MTK_CORE_CTL_MODULE=1 -DCONFIG_MTK_SCHEDULER_MODULE=1 -DCONFIG_MTK_CPUFREQ_SUGOV_EXT_MODULE=1 -DCONFIG_MTK_CORE_PAUSE=1 -DCONFIG_MTK_GEARLESS_SUPPORT=1 -DCONFIG_MTK_OPP_CAP_INFO=1 -DCONFIG_MTK_OPP_MIN=1 -DCONFIG_MTK_SCHED_VIP_TASK=1 -DCONFIG_MTK_THERMAL_INTERFACE_MODULE=1"

# 2c. task_turbo.ko (depends on cpufreq_sugov_ext)
build_and_stage task_turbo "${MTK_SRC}/task_turbo" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_TASK_TURBO=m \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_MTK_TASK_TURBO_MODULE=1 -DCONFIG_MTK_CPUFREQ_SUGOV_EXT_MODULE=1"

# 2c-4. mtk_perf_common.ko (clean-room perf tracker / boost arbiter)
build_and_stage mtk_perf_common "${MTK_SRC}/perf_common" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_PERF_COMMON=m

# 2d. touch_boost.ko (depends on scheduler, powerhal_cpu_ctrl, mtk_perf_ioctl, mtk_ioctl_touch_boost)
build_and_stage touch_boost "${MTK_SRC}/touch_boost" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_TOUCH_BOOST=m \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_MTK_TOUCH_BOOST_MODULE=1 -DCONFIG_MTK_SCHEDULER_MODULE=1"

# 2e. mtk_cm_mgr.ko (depends on mtk_cm_ipi, mtk_disp_notify)
build_and_stage mtk_cm_mgr "${MTK_SRC}/cm_mgr" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_CM_MGR=m \
	CONFIG_MTK_CM_MGR_MT6897=n \
	CONFIG_MTK_CM_IPI=m \
	CONFIG_MTK_DVFSRC=m \
	CONFIG_MTK_DRAMC=m \
	EXTRA_CFLAGS="-DCONFIG_MTK_CM_MGR_MODULE=1 -DCONFIG_MTK_CM_IPI_MODULE=1 -DCONFIG_MTK_DVFSRC_MODULE=1 -DCONFIG_MTK_DRAMC_MODULE=1"

# 2f. mtk_cm_mgr_mt6897.ko (depends on mtk_cm_mgr, mtk-dvfsrc, mtk_dramc, mtk_cm_ipi)
build_and_stage mtk_cm_mgr_mt6897 "${MTK_SRC}/cm_mgr" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_CM_MGR=n \
	CONFIG_MTK_CM_MGR_MT6897=m \
	CONFIG_MTK_CM_IPI=m \
	CONFIG_MTK_DVFSRC=m \
	CONFIG_MTK_DRAMC=m \
	EXTRA_CFLAGS="-DCONFIG_MTK_CM_MGR_MT6897_MODULE=1 -DCONFIG_MTK_CM_MGR_MODULE=1 -DCONFIG_MTK_CM_IPI_MODULE=1 -DCONFIG_MTK_DVFSRC_MODULE=1 -DCONFIG_MTK_DRAMC_MODULE=1"

# 2g. mtk_qos.ko (depends on sspm_v3, mtk_dramc, emi, tinysys-scmi)
build_and_stage mtk_qos "${MTK_SRC}/qos" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_QOS_FRAMEWORK=m \
	CONFIG_MTK_TINYSYS_SSPM_V3=y \
	CONFIG_MTK_TINYSYS_SSPM_V2=n \
	CONFIG_MTK_TINYSYS_SCMI=m \
	CONFIG_MTK_DRAMC=m \
	CONFIG_MTK_EMI=m \
	EXTRA_CFLAGS="-DCONFIG_MTK_QOS_FRAMEWORK_MODULE=1 -DCONFIG_MTK_QOS_MT6893=1 -DCONFIG_MTK_TINYSYS_SSPM_V3=1 -DCONFIG_MTK_TINYSYS_SCMI_MODULE=1 -DCONFIG_MTK_DRAMC_MODULE=1 -DCONFIG_MTK_EMI_MODULE=1"

# 2g-1. mtk_gpu_hal.ko (clean-room 83-export GPU HAL dispatcher)
build_and_stage mtk_gpu_hal "${MTK_SRC}/gpu_hal" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_GPU_HAL=m

# 2g-2. mtk_gpufreq_wrapper.ko (clean-room dispatcher with commit dedup; depends on mtk_gpu_hal)
build_and_stage mtk_gpufreq_wrapper "${MTK_SRC}/gpufreq_wrapper" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_GPUFREQ_WRAPPER=m

# 2h. mtk_gpu_qos.ko (depends on mtk_gpu_hal, mtk_gpufreq_wrapper, mtk_qos)
build_and_stage mtk_gpu_qos "${MTK_SRC}/gpu_qos" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_GPU_QOS=m \
	QOS_SRC="${MTK_SRC}/qos" \
	EXTRA_CFLAGS="-DCONFIG_MTK_GPU_QOS_MODULE=1 -DCONFIG_MTK_QOS_MT6893=1"

# 3. ged.ko (depends on gpufreq/gpueb/sspm/system_heap/mediatek-drm/mtk_gpu_qos)
build_and_stage ged "${MTK_SRC}/ged" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_GPU_SUPPORT=m \
	CONFIG_MTK_GPU_COMMON_DVFS_SUPPORT=y \
	CONFIG_MTK_GPUFREQ_V2=y \
	CONFIG_MTK_GPU_SWPM_SUPPORT=y \
	CONFIG_MTK_TINYSYS_SSPM_SUPPORT=y \
	CONFIG_MTK_TINYSYS_SSPM_V3=y \
	CONFIG_MTK_QOS_FRAMEWORK=y \
	CONFIG_MTK_GPU_QOS=y \
	CONFIG_MTK_GPUEB_SUPPORT=y \
	CONFIG_MTK_FPSGO_V3=m \
	EXTRA_CFLAGS="-DCONFIG_DEVICE_MODULES_DRM_MEDIATEK_MODULE=1 -DCONFIG_MTK_FPSGO_V3_MODULE=1 -DCONFIG_MTK_GPUEB_SUPPORT_MODULE=1 -DCONFIG_MTK_GPUFREQ_V2=1 -DCONFIG_MTK_GPU_COMMON_DVFS_SUPPORT=1 -DCONFIG_MTK_GPU_MT6897_SUPPORT_MODULE=1 -DCONFIG_MTK_GPU_QOS_MODULE=1 -DCONFIG_MTK_GPU_SUPPORT_MODULE=1 -DCONFIG_MTK_GPU_SWPM_SUPPORT=1 -DCONFIG_MTK_QOS_FRAMEWORK=1 -DCONFIG_MTK_TINYSYS_SSPM_SUPPORT_MODULE=1 -DCONFIG_MTK_TINYSYS_SSPM_V3=1"

# 4. mali_kbase_mt6897_r44.ko (depends on ged)
build_and_stage mali_kbase_mt6897_r44 "${MTK_SRC}/mali" "${SYMVERS_DIR}/cumulative.symvers" \
	BUILD_RULE=OOT \
	MTK_PLATFORM_VERSION=mt6897 \
	LOCAL_MTK_GPU_VERSION="mali avalon r44p1" \
	DEVCIE_MODULES_INCLUDE="-I${DEVICE_MODULES_PATH}/include -I${DEVICE_MODULES_PATH}/drivers/misc/mediatek/trusted_mem/public -I${DEVICE_MODULES_PATH}/drivers/dma-buf/heaps" \
	CONFIG_MTK_GPU_SUPPORT=m \
	CONFIG_MTK_GPUFREQ_V2=y \
	CONFIG_MTK_GPU_COMMON_DVFS_SUPPORT=y \
	CONFIG_MTK_GPU_SWPM_SUPPORT=y \
	CONFIG_MTK_TINYSYS_SSPM_SUPPORT=y \
	EXTRA_CFLAGS="-D__ANDROID_COMMON_KERNEL__ -DCONFIG_MTK_GPUFREQ_V2=1 -DCONFIG_MTK_GPU_SWPM_SUPPORT=1 -DCONFIG_MTK_AEE_FEATURE=1 -DCONFIG_MTK_AEE_AED_MODULE=1 -DCONFIG_MTK_AEE_IPANIC=1 -DCONFIG_MTK_TINYSYS_SSPM_SUPPORT_MODULE=1 -DCONFIG_MTK_GPU_SUPPORT_MODULE=1 -DCONFIG_MTK_TRUSTED_MEMORY_SUBSYSTEM_MODULE=1 -DCONFIG_MTK_GZ_KREE=1"

# 5. mtk_fpsgo.ko (depends on cpufreq_sugov_ext, scheduler, ged)
build_and_stage mtk_fpsgo "${MTK_SRC}/fpsgo_v3" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_FPSGO_V3=m \
	CONFIG_MTK_GEARLESS_SUPPORT=y \
	CONFIG_MTK_GPU_COMMON_DVFS_SUPPORT=y \
	CONFIG_MTK_OPP_CAP_INFO=y \
	CONFIG_MTK_OPP_MIN=y \
	CONFIG_MTK_SCHED_FAST_LOAD_TRACKING=y \
	CONFIG_MTK_SCHED_GROUP_AWARE=y \
	CONFIG_MTK_SCHED_VIP_TASK=y \
	CONFIG_NONLINEAR_FREQ_CTL=y \
	CONFIG_MTK_CM_MGR=m \
	CONFIG_MTK_DVFSRC=m \
	EXTRA_CFLAGS="-DCONFIG_MAX_NR_CPUS=8 -DCONFIG_NONLINEAR_FREQ_CTL=1 -DCONFIG_DEVICE_MODULES_DRM_MEDIATEK_MODULE=1 -DCONFIG_MTK_CM_MGR_MODULE=1 -DCONFIG_MTK_DVFSRC_MODULE=1 -DCONFIG_MTK_CORE_CTL_MODULE=1 -DCONFIG_MTK_CPUFREQ_SUGOV_EXT_MODULE=1 -DCONFIG_MTK_FPSGO_V3_MODULE=1 -DCONFIG_MTK_GEARLESS_SUPPORT=1 -DCONFIG_MTK_GPU_COMMON_DVFS_SUPPORT=1 -DCONFIG_MTK_GPU_SUPPORT_MODULE=1 -DCONFIG_MTK_OPP_CAP_INFO=1 -DCONFIG_MTK_OPP_MIN=1 -DCONFIG_MTK_SCHEDULER_MODULE=1 -DCONFIG_MTK_SCHED_FAST_LOAD_TRACKING=1 -DCONFIG_MTK_SCHED_GROUP_AWARE=1 -DCONFIG_MTK_SCHED_VIP_TASK=1 -DCONFIG_MTK_THERMAL_INTERFACE_MODULE=1"

# 5a. fpsgo.ko (clean-room leaf plugin attaching to native mtk_fpsgo)
build_and_stage fpsgo "${MTK_SRC}/fpsgo" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_FPSGO_LEAF=m

# 5b. frs.ko (depends on mtk_fpsgo)
build_and_stage frs "${MTK_SRC}/frs" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_MTK_FRS=m \
	CONFIG_MTK_FPSGO_V3=m \
	FPSGO_SRC="${MTK_SRC}/fpsgo_v3" \
	EXTRA_CFLAGS="-DCONFIG_MTK_FRS_MODULE=1 -DCONFIG_MTK_FPSGO_V3=1 -DCONFIG_MTK_FPSGO_V3_MODULE=1"

# 6. nt36532.ko (hardened Novatek NT36532 touchscreen driver from driver/)
build_and_stage nt36532 "${SRCTREE}/driver" "${SYMVERS_DIR}/cumulative.symvers" \
	CONFIG_TOUCHSCREEN_NT36xxx_HOSTDL_SPI=m

for modname in "${NATIVE_TARGETS[@]}"; do
	if [[ ! -s "${STAGE_DIR}/${modname}.ko.zst" ]]; then
		echo "ERROR: expected staged module ${modname}.ko.zst is missing or empty" >&2
		exit 1
	fi
done

echo ">>> Staged native modules summary:"
ls -lh "${STAGE_DIR}"/*.ko.zst
du -ch "${STAGE_DIR}"/*.ko.zst | tail -n 1
echo ">>> [Pass 2] Done in $(( $(date +%s) - p2_start ))s"

# ---------------------------------------------------------------------------
# Pass 3: Re-link vmlinux + Image (or Image.gz) with embedded .ko.zst blobs
# ---------------------------------------------------------------------------
if [[ "${SKIP_PASS3}" -eq 0 ]]; then
	p3_start=$(date +%s)
echo ">>> [Pass 3] Re-linking vmlinux + ${PASS3_TARGET} with embedded .ko.zst blobs..."
	"${SRCTREE}/scripts/config" --file "${OUT}/.config" \
		--enable CONFIG_APHELION_NATIVE_MODS \
		--set-str CONFIG_APHELION_NATIVE_MODS_DIR "${STAGE_DIR}"
	"${MAKE_COMMON[@]}" olddefconfig
	"${MAKE_COMMON[@]}" "${PASS3_TARGET}"
	IMG_PATH="${OUT}/arch/arm64/boot/${PASS3_TARGET}"
	ls -lh "${IMG_PATH}"
	IMG_SIZE="$(stat -c%s "${IMG_PATH}")"
	printf "%s = %d bytes (%.2f MiB) / 64 MiB boot partition\n" \
		"${PASS3_TARGET}" "${IMG_SIZE}" "$(awk -v sz="${IMG_SIZE}" 'BEGIN{printf "%.2f", sz/1048576}')"
	if [[ "${IMG_SIZE}" -gt 65011712 ]]; then
		echo "ERROR: ${PASS3_TARGET} (${IMG_SIZE} B) exceeds safe 62 MiB threshold for 64 MiB boot partition" >&2
		exit 1
	fi
	echo ">>> [Pass 3] Done in $(( $(date +%s) - p3_start ))s"
fi
