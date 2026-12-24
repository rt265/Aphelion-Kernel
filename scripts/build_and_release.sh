#!/usr/bin/env bash
set -e

# ==========================================
# Configuration & Paths (override via environment)
# ==========================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
KERNEL_DIR="${KERNEL_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd -P)}"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${KERNEL_DIR}/.." && pwd -P)}"
OUT_DIR="${OUT_DIR:-${KERNEL_DIR}/out}"
RELEASE_DIR="${RELEASE_DIR:-${PROJECT_ROOT}/released}"
BOOT_TEMPLATE="${BOOT_TEMPLATE:-${PROJECT_ROOT}/images/boot.img}"
KEY_FILE="${KEY_FILE:-${KERNEL_DIR}/Documentation/releases/testkey_rsa2048.pem}"
STOCK_MODULES_ROOT="${STOCK_MODULES_ROOT:-${HOME}/inspect_modules}"
APHELION_MODULE_DIRS="${APHELION_MODULE_DIRS:-${STOCK_MODULES_ROOT}/lib/modules:${STOCK_MODULES_ROOT}/vendor_dlkm_stock/lib/modules:${STOCK_MODULES_ROOT}/system_dlkm_stock/lib/modules}"
DEFCONFIG="${DEFCONFIG:-aphelion_defconfig}"
ARCH="${ARCH:-arm64}"
SUBARCH="${SUBARCH:-arm64}"

# Use the vendor-validated Neutron Clang toolchain, never silently fall back.
CLANG_DIR="${CLANG_DIR:-$HOME/toolchains/neutron-clang/bin}"
if [ ! -x "${CLANG_DIR}/clang" ]; then
    echo "[-] Required Neutron Clang 06092026 is missing at ${CLANG_DIR} (override with CLANG_DIR)."
    exit 1
fi
CLANG_VERSION_LINE="$("${CLANG_DIR}/clang" --version | head -n 1)"
case "${CLANG_VERSION_LINE}" in
    *"Neutron clang version 24.0.0git"*) ;;
    *)
        echo "[-] Expected Neutron Clang 06092026 (LLVM 24.0.0git), got: ${CLANG_VERSION_LINE}"
        exit 1
        ;;
esac
export PATH="${CLANG_DIR}:${PATH}"

# Check for flags
PRUNE_OUT=false
for arg in "$@"; do
    case $arg in
        --prune|--prune-out)
            PRUNE_OUT=true
            ;;
        --defconfig=*)
            DEFCONFIG="${arg#*=}"
            ;;
    esac
done

echo "=========================================="
echo " Starting Optimized Kernel Build via WSL  "
echo "=========================================="
echo "[*] Kernel Source : ${KERNEL_DIR}"
echo "[*] Output Dir    : ${OUT_DIR}"
echo "[*] Toolchain     : ${CLANG_DIR} ($(clang --version | head -n 1))"
echo "[*] Defconfig     : ${DEFCONFIG}"
echo "[*] Architecture  : ${ARCH}"

# 1. Setup ccache configuration (safe defaults: no sloppiness flags).
if command -v ccache >/dev/null 2>&1; then
    export CCACHE_DIR="${CCACHE_DIR:-$HOME/.ccache}"
    export CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-40G}"
    ccache -M "${CCACHE_MAXSIZE}" > /dev/null 2>&1
    ccache -o compression=true > /dev/null 2>&1
    ccache -o sloppiness= > /dev/null 2>&1
    CC_WRAPPER="ccache clang"
else
    echo "[!] ccache not found; continuing without compiler cache."
    CC_WRAPPER="clang"
fi

# 2. Stable build identity preserves the known-good vermagic and reproducibility.
#    CONFIG_LOCALVERSION is "-aphelion-v1.9.0-nightly"; setting LOCALVERSION=+ forces
#    the release suffix "6.1.196-aphelion-v1.9.0-nightly+" regardless of tags.
export LOCALVERSION="+"
export TZ='UTC'
export KBUILD_BUILD_USER='builder'
export KBUILD_BUILD_HOST='wsl'
export ARCH="${ARCH}"
export SUBARCH="${SUBARCH}"

cd "${KERNEL_DIR}"

if [ -z "${KBUILD_BUILD_TIMESTAMP:-}" ]; then
    commit_epoch="$(git -C "${KERNEL_DIR}" log -1 --format=%ct)"
    KBUILD_BUILD_TIMESTAMP="$(date -u -d "@${commit_epoch}" '+%a %b %d %H:%M:%S UTC %Y')"
fi
export KBUILD_BUILD_TIMESTAMP

# 3. Create out directory
mkdir -p "${OUT_DIR}"

# 4. Generate defconfig and ensure non-interactive olddefconfig
echo "[*] Applying config: ${DEFCONFIG}..."
make ARCH="${ARCH}" LLVM=1 O="${OUT_DIR}" "${DEFCONFIG}"
make ARCH="${ARCH}" LLVM=1 O="${OUT_DIR}" olddefconfig

# 5. Compile Kernel Image with all available CPU threads
echo "[*] Compiling Kernel Image with Kbuild & ccache (-j$(nproc))..."
make -j"$(nproc)" ARCH="${ARCH}" LLVM=1 O="${OUT_DIR}" CC="${CC_WRAPPER}" Image

# 6. Verification Step
TARGET_IMAGE="${OUT_DIR}/arch/arm64/boot/Image"
if [ ! -f "${TARGET_IMAGE}" ]; then
    echo "[-] ERROR: Kernel Image failed to compile!"
    exit 1
fi
echo "[+] Compilation successful: ${TARGET_IMAGE}"
if command -v ccache >/dev/null 2>&1; then
    echo "[*] ccache Statistics:"
    ccache -s | head -n 8
fi

# 6.5 Zero-Bootloop Pre-Flight Symbol & Config Audit
if [ -f "${KERNEL_DIR}/scripts/audit_vendor_symbols.py" ]; then
    APHELION_MODULE_DIRS="${APHELION_MODULE_DIRS}" \
        python3 "${KERNEL_DIR}/scripts/audit_vendor_symbols.py" "${OUT_DIR}"
else
    echo "[-] Mandatory vendor-module audit script is missing."
    exit 1
fi

# 7. Verify the signed image before replacing the current release.
if [ ! -f "${BOOT_TEMPLATE}" ] || [ ! -f "${KEY_FILE}" ]; then
    echo "[-] Required boot template (${BOOT_TEMPLATE}) or AVB signing key (${KEY_FILE}) is missing."
    exit 1
fi
WORK_DIR=$(mktemp -d)
trap 'rm -rf "${WORK_DIR}"' EXIT
cd "${WORK_DIR}"
magiskboot unpack "${BOOT_TEMPLATE}"
cp -p "${TARGET_IMAGE}" ./kernel
magiskboot repack "${BOOT_TEMPLATE}"
avbtool erase_footer --image ./new-boot.img > /dev/null 2>&1 || true
avbtool add_hash_footer --image ./new-boot.img --partition_name boot --partition_size 67108864 \
    --key "${KEY_FILE}" --algorithm SHA256_RSA2048
mv ./new-boot.img ./boot.img
avbtool verify_image --image ./boot.img --key "${KEY_FILE}"
magiskboot unpack ./boot.img
cmp "${TARGET_IMAGE}" ./kernel

# Release & Storage Synchronization
echo "[*] Synchronizing to release directory..."
mkdir -p "${RELEASE_DIR}"

# Copy new verified raw kernel and config (previous files are kept)
TIMESTAMP=$(date +"%Y%m%d_%H%M%S")
cp -p "${TARGET_IMAGE}" "${RELEASE_DIR}/Image"
cp -p "${OUT_DIR}/.config" "${RELEASE_DIR}/build_config_${TIMESTAMP}.config"
cp -p "${WORK_DIR}/boot.img" "${RELEASE_DIR}/boot.img"
cd "${RELEASE_DIR}"
sha256sum "build_config_${TIMESTAMP}.config" > "build_config_${TIMESTAMP}.config.sha256"
sha256sum boot.img > boot.img.sha256
sha256sum Image > Image.sha256
cd "${KERNEL_DIR}"

# 8. Kbuild Optimization vs. Optional Storage Cleanup
if [ "$PRUNE_OUT" = true ]; then
    echo "[*] --prune requested: Pruning intermediate object files from out/..."
    find "${OUT_DIR}" -name "*.o" -delete
    find "${OUT_DIR}" -name "*.cmd" -delete
    echo "[+] Intermediate .o and .cmd files pruned to save disk space."
else
    echo "[*] KBUILD PRESERVATION ACTIVE: Preserving .o and .cmd files in ${OUT_DIR}."
    echo "[*] Incremental builds for code edits will take ~5-15 seconds!"
    echo "[*] (Pass --prune if you ever want to free intermediate disk space)."
fi

echo "=========================================="
echo " Done! Release artifacts written to:      "
echo " ${RELEASE_DIR} "
echo "=========================================="
