<img src="Documentation/assets/banner.svg" alt="Aphelion Kernel — Lenovo Idea Tab Pro 12.7 (TB373FU / TB375FC)" width="100%"/>

<div align="center">

# Aphelion Kernel

### Lenovo Idea Tab Pro / XiaoXin Pad Pro 12.7 2025 | TB373FU / TB375FC | MT6897 (Dimensity 8300)

[![Release](https://img.shields.io/github/v/release/rt265/Aphelion-Kernel?style=flat-square)](https://github.com/rt265/Aphelion-Kernel/releases/latest)
[![Source](https://img.shields.io/badge/Source-aphelion--public-blue?style=flat-square)](https://github.com/rt265/Aphelion-Kernel/tree/aphelion-public)
[![License](https://img.shields.io/badge/License-GPL--2.0-green?style=flat-square)](COPYING)

[Download](https://github.com/rt265/Aphelion-Kernel/releases/latest) | [Installation](#installation) | [Documentation](Documentation/) | [Changelog](CHANGELOG.md)

</div>

## Overview

**Aphelion Kernel** is an ultra-optimized, high-performance, and KMI-compliant Android 14 GKI kernel customized specifically for the **Lenovo Idea Tab Pro / XiaoXin Pad Pro 12.7 2025 (TB373FU / TB375FC)** powered by the MediaTek MT6897 (Dimensity 8300) SoC.

The kernel tree is aligned directly with Google's official Android Common Kernel (ACK) **`android14-6.1-lts`**, ensuring absolute compliance with Android's frozen Kernel Module Interface (KMI) and 100% binary ABI compatibility with stock MediaTek hardware drivers.

> [!NOTE]
>
> This fork also adapts/references features from Evans Mike's [Optimistic GKI Kernel](https://github.com/etnperlong/android_gki_kernel_6.1_optimistic), such as [Re-Kernel](https://github.com/Sakion-Team/Re-Kernel) and other optimizations. Thanks to the community 💖
>
> As you can see, I use AI to develop this fork. It may not be stable. If you are concerned, just go to [Xeno761's original project](https://github.com/Xeno761/Aphelion-Kernel). I maintain this fork for personal use.


## Build Information

| Component | Details |
| --- | --- |
| Target Device | Lenovo Idea Tab Pro / XiaoXin Pad Pro 12.7 2025 (TB373FU / TB375FC / MT6897 / Dimensity 8300) |
| Architecture | ARMv9 ARM64 (`aarch64`) |
| Base Tree | Google ACK `android14-6.1-lts` (Linux 6.1.196 LTS) |
| Toolchain | [Neutron Clang](https://github.com/Neutron-Toolchains/clang-build-catalogue) `06092026` (LLVM 24.0.0git; ThinLTO + ccache; `-march=armv9-a -mtune=cortex-a715`) |
| Status | Verified on-device (TB375FC); Build-verified with Neutron Clang `06092026` |
| Active Display Mode | 1840 x 2944 @ 144.0 Hz |
| Build Outputs | CI: AnyKernel3 ZIP (`flashable`) and raw `Image` + config (`flashable`/`image_only`); local `scripts/build_and_release.sh`: 64 MiB AVB-signed `boot.img` (67,108,864 bytes) |

> [!NOTE]
> The source strictly preserves KMI boundary compatibility: core exported struct sizes in `include/linux/` remain unaltered. Task, scheduler, and namespace additions utilize Android KABI reserved fields (`ANDROID_KABI_RESERVE`).

---

## Added Over Stock

### 1. Scheduler, Profiles & Display Responsiveness
- **Adaptive kernel profiles (`/sys/kernel/aphelion_profile/{mode,status}`):** Select `battery`, `balanced` (boot default), `performance`, or `gaming` (and `reset`/`default` back to balanced). One write updates live PELT half-life (32 / 16 / 8 / 8 ms), `sugov_ext` margins (lit/big/prime), GED DCS, `vfs_cache_pressure`, `vmstat` interval, and `dirty_writeback_interval`.
- **BORE (Burst-Oriented Response Enhancer) scheduler (`CONFIG_SCHED_BORE=y`):** Burst-aware CFS weighting (weight-based BORE 5.1.0 logic) that prioritizes interactive tasks while keeping KMI-safe scheduler layout; can be disabled at runtime with `sched_bore=0`.
- **144 Hz scheduling & idle tuning:** CFS `latency=4 ms`, `min_granularity=0.5 ms`, `wakeup_granularity=0.5 ms`, `migration_cost=0.3 ms`; `CACHE_HOT_BUDDY=false`; util-aware TEO cpuidle governor (`cpuidle.governor=teo`); optional `cpufreq_bouncing` module (default `enable=0`).
- **ARM64 tuning:** `-march=armv9-a -mtune=cortex-a715`, aligned `clear_page()`, and `arch/arm64/lib/copy_page.S` synced with Linux `v6.12`.

### 2. Memory, ZRAM & Compression
- **Built-in ZRAM/zsmalloc:** `CONFIG_ZRAM=y` and `CONFIG_ZSMALLOC=y` are monolithic drivers in `vmlinux`.
- **64 KB ContPTE:** `CONFIG_ARM64_CONTPTE=y` with the `CVE-2026-99875` and `CVE-2026-43486` fixes.
- **Async memory offloads:** `kcompressd` swap writeback offload (`/proc/sys/vm/kcompressd`, default `24`, range `0..256`), `kshrink_slabd` global slab reclaim off the highest-indexed Prime core, `le9uo` working-set protection (`anon_min_ratio=15`, `clean_low_ratio=10`, `clean_min_ratio=3`), and KSM `smart_scan` exponential backoff (`/sys/kernel/mm/ksm/smart_scan`, default `1`).
- **Multi-compression ZRAM:** Default compressor is **LZ4KD** (`CONFIG_ZRAM_DEF_COMP="lz4kd"`), with **LZ4KDR 1.5**, LZ4, LZ4HC, LZO, and **ZSTD 1.5.7** available; **ZRAM-IR 1.4** immediate recompression is tunable via `/proc/sys/vm/zram_recomp_immediate` (default `1`, range `0..3`).
- **Accelerated LZ4:** LZ4 `1.12.0` with ARM64 NEON `lz4armv8.S` decode, guarded by `may_use_simd()`.
- **Transparent Huge Pages:** `CONFIG_CMDLINE` sets `transparent_hugepage=madvise`; if a GKI bootloader appends `transparent_hugepage=never`, the parser keeps `madvise` active while still allowing sysfs overrides.
- **VM watermarks:** `watermark_boost_factor=0`, `watermark_scale_factor=40`, `compaction_proactiveness=0`.

### 3. Root, Hiding & Security
- **BakaSU / ReSukiSU:** In-tree `KernelSU` submodule (`rt265/BakaSU`, merging upstream `Xeno761/BakaSU` `aphelion-main`) with `CONFIG_KSU_MULTI_MANAGER_SUPPORT=y`, dynamic UAPI 3–7 negotiation (including FinaSU UAPI 7 `GET_UID_POLICY_SNAPSHOT`, `GET_UID_POLICY_EVENT_FD`, and `CHECK_FASTBOOTD`), FinaSU helpers, modular `selinux_hide`, `module_blacklist`, and `preinit`.
- **SUSFS v2.4.0 (`CONFIG_KSU_SUSFS=y`):** `SUS_PATH`, `SUS_MOUNT`, `SUS_KSTAT`, `SPOOF_UNAME`, `ENABLE_LOG`, `HIDE_KSU_SUSFS_SYMBOLS`, `SPOOF_CMDLINE_OR_BOOTCONFIG`, `OPEN_REDIRECT`, `SUS_MAP`, and `PRIORITY_UID_FILTER`.
- **Manager certificates:** Built-in recognition for BakaSU/ReSukiSU, Official KernelSU, KernelSU-Next (official + alt/debug key), FinaSU (plus dynamic manager), SukiSU-Ultra, MilkSU, Wild KSU, and generic dynamic manager.
- **NoMount, BBG & Re:Kernel:** NoMount v2.4.1 (`CONFIG_NOMOUNT=y`), Baseband-guard LSM (`CONFIG_BBG=y`, `baseband_guard` in `CONFIG_LSM`), and Re:Kernel 11.7 (`CONFIG_REKERNEL=y`, GenL v1, passive until a compatible client attaches).
- **Hardening:** `CONFIG_RANDOM_KMALLOC_CACHES=y` (16-way kmalloc cache randomization); `CONFIG_KASAN=y` + `CONFIG_KASAN_HW_TAGS=y` retained for GKI struct ABI parity with `kasan=off` on the cmdline.

### 4. Native MT6897 Stack, GPU & Touch
- **23 embedded native modules:** The 3-pass build embeds and audits `cpufreq_sugov_ext`, `cpufreq_bouncing`, `cpuqos_v3`, `load_track`, `uload_ind`, `extend_reclaim`, `scheduler`, `lenovohyperSched`, `mtk_core_ctl`, `powerhal_cpu_ctrl`, `mtk_perf_common`, `touch_boost`, `mtk_cm_mgr`, `mtk_cm_mgr_mt6897`, `mtk_qos`, `mtk_gpu_hal`, `mtk_gpu_qos`, `ged`, `mali_kbase_mt6897_r44`, `mtk_fpsgo`, `fpsgo`, `frs`, and `nt36532`. These supersede matching stock modules in `load_module()` with stock fallback (`aphelion.native_mods=0` or `aphelion.native_mods_exclude=...` disables substitution). `task_turbo.ko` and `mtk_gpufreq_wrapper.ko` remain stock.
- **Mali-G615 `r44p1`:** Release build (`CONFIG_MALI_DEBUG := n` with trimmed debug options), plus `CONFIG_MALI_MTK_ADAPTIVE_POWER_POLICY := y`, `CONFIG_MALI_MTK_GLB_PWROFF_TIMEOUT := y`, and experimental `CONFIG_MALI_MTK_GPU_DVFS_ASYNC := y` (restored by the v1.9.0 hotfix after fixing the 1000x global-poweroff timeout bug).
- **`powerhal_cpu_ctrl` / FPSGO:** Fixed `freq_qos_add_request()` return check (`>= 0`, avoiding the live `kernel/power/qos.c` warning), edge-triggered ADPF `<80%` headroom gating, and read-only `/proc/fpsgo_aphelion` quota telemetry.
- **Novatek NT36532 touch driver:** Wake diag-mode reset, activity-gated recalibration (event-driven by default; optional periodic `rek_interval_ms` 10000–86400000 ms with 250 ms idle gap and 25 s minimum spacing, palm rejection preserved), pen-exit refresh, bounded contact/pen release after 3 consecutive awake `XFER_ERROR` frames, controller health watchdog with root-only `/proc/nvt_health` diagnostics, and RT SPI message pump (`spi-mt65xx`).

### 5. Storage, Networking & Extras
- **Storage & ACK 6.1.196 fixes:** ADIOS default MQ I/O scheduler (`CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y`), F2FS `critical_task_priority` (`CAP_SYS_NICE`, `100..139`, `s_umount`-protected), EROFS buffer resize fix, RCU lazy shrink underflow fix, UFS WriteBooster 40% flush threshold, and `clk_gating.delay_ms=20`.
- **Filesystems:** NTFS3 (`CONFIG_NTFS3_FS=y`, LZX/Xpress, POSIX ACL), tmpfs extended attributes/ACLs, and stock EROFS, F2FS, ext4, and exFAT.
- **Networking:** BBRv3 default (`CONFIG_DEFAULT_BBR=y`) plus opt-in TCP PLB (`/sys/module/tcp_bbr/parameters/plb_enabled`, default `0`), HTCP/DCTCP, FQ/CAKE, `TFO=3`, `tcp_mtu_probing=1`, WireGuard (`=y`), AmneziaWG (`=m`), IPv6 NAT, nftables, Docker NAT matchers, and IPSet.
- **Crypto:** ARM64 Crypto Extensions (`AES_ARM64_CE_CCM`, `SHA1_ARM64_CE`, `SHA3_ARM64`, `NHPOLY1305_NEON`).
- **Gaming & containers:** NTSYNC (`/dev/ntsync`, mode `0666`), System V IPC, cgroups (`CONFIG_CGROUP_DEVICE=y`, `CONFIG_CGROUP_PIDS=y`), UTS/IPC/USER/PID/NET namespaces, `SECCOMP`, MACVLAN/veth, and `devtmpfs` (`CONFIG_DEVTMPFS=y` without automount).
- **USB & standby:** USB storage, USB serial, USB Ethernet (RNDIS/AX88xxx/CDCs/AQC111), USB video class, USBIP, `CONFIG_SUSPEND_SKIP_SYNC=y`, and opt-in RCU Boeffla wakelock blocker (empty by default at `/sys/class/misc/boeffla_wakelock_blocker/wakelock_blocker`).
- **Controller feedback:** Xbox rumble/LEDs, Nintendo force feedback, and Logitech rumble/FF.

### 6. Debug Tax & Kernel Command Line
- **Disabled/trimmed:** `CONFIG_UBSAN` (and derived trap/bounds checks), `CONFIG_ZERO_CALL_USED_REGS`, `CONFIG_SLUB_DEBUG`, `CONFIG_WQ_WATCHDOG`, `CONFIG_PM_DEBUG`, `CONFIG_DEBUG_MEMORY_INIT`, `CONFIG_INIT_ON_ALLOC_DEFAULT_ON`, and `CONFIG_INIT_ON_FREE_DEFAULT_ON`.
- **Retained in release defconfig:** KASAN HW tags for GKI struct ABI parity (disabled at boot by `kasan=off`), KUnit framework with tests disabled (`CONFIG_KUNIT=y`, `CONFIG_KUNIT_TEST` unset), plus `CONFIG_PAGE_OWNER=y`, `CONFIG_PER_VMA_LOCK_STATS=y`, `CONFIG_SCHEDSTATS=y`, and `CONFIG_FTRACE=y`.
- **Kernel command line defaults (`CONFIG_CMDLINE`):** `console=ttynull stack_depot_disable=on workqueue.power_efficient=1 kfence.sample_interval=0 rcutree.jiffies_till_first_fqs=16 rcutree.jiffies_till_next_fqs=16 rcutree.enable_rcu_lazy=1 transparent_hugepage=madvise kvm-arm.mode=protected bootconfig ioremap_guard cpuidle.governor=teo kasan=off`. `CONFIG_PANIC_ON_OOPS` is not set; no `panic=` default is forced.

For comprehensive architectural details, see [Documentation/features.md](Documentation/features.md).

---

## Installation

> [!NOTE]
> GitHub Releases and CI publish a kernel-only AnyKernel3 ZIP and raw `Image` (plus config/metadata); CI does not produce a `boot.img`. A prebuilt 64 MiB AVB-signed `boot.img` is only produced locally by `scripts/build_and_release.sh` using your own stock `boot.img` template.

> [!WARNING]
> Use this image ONLY with the matching TB373FU/TB375FC firmware and vendor-module setup. The bootloader must already be unlocked. Always keep a tested backup of your stock `boot.img` before flashing.

### 0. Get the kernel or a boot.img

- **Recommended (recovery):** download `Aphelion-Kernel-<version>-<commit>-MT6897.zip` from the latest release and flash it from recovery or via `adb sideload`. The installer preserves your stock ramdisk and replaces only the kernel in `boot` — see [Documentation/flashing.md](Documentation/flashing.md). Never flash this ZIP with fastboot.
- **Fastbootd route:** download the release `Image` (or the `aphelion-kernel` artifact zip from a successful Actions run, which contains `Image`) and repack it into your own stock `boot.img`:

  1. Prepare your original `boot.img` and `magiskboot` (for example [Uevo001/magiskboot-linux](https://github.com/Uevo001/magiskboot-linux)).
  2. Put `boot.img`, `Image`, and `magiskboot` in the same working directory.
  3. Repack the kernel:

```sh
./magiskboot unpack boot.img
cp -f Image kernel
./magiskboot repack boot.img
```

  4. `magiskboot` produces `new-boot.img`. Flash that image using the fastbootd steps below.
- **Local signed boot.img:** `scripts/build_and_release.sh` builds and AVB-signs a 64 MiB `boot.img` from a stock `boot.img` template using the public AVB test key (`Documentation/releases/testkey_rsa2048.pem`).

### 1. Enter Fastbootd

Reboot the tablet into userspace fastboot (**fastbootd**):

```sh
adb reboot fastboot
```

Verify the target device and active slot:

```sh
fastboot devices
fastboot getvar product
fastboot getvar is-userspace
fastboot getvar current-slot
```

Ensure **`is-userspace: yes`** and verify your current slot (e.g. `a`). Ordinary bootloader-fastboot writes are unreliable on this platform; **always use fastbootd**.

### 2. Flash Boot Partition

Flash the boot image you built to the active slot (replace `boot_a` with `boot_b` if your slot is `b`):

```sh
fastboot flash boot_a boot.img   # use new-boot.img if you repacked manually
fastboot reboot
```

Do not flash `vendor_boot`, `dtbo`, `vbmeta`, or `*_dlkm` partitions during standard installation.

### 3. Optional Touchscreen Repack (Novatek NT36532) & Vendor Boot Repacker

The kernel `Image` already embeds the hardened Novatek NT36532 driver as one of its 23 native modules, which supersedes the stock `nt36532.ko` at load time. If your setup loads the touch driver from `vendor_boot` or you need to update that vendor module independently, you can also bake the same fixed driver into your `vendor_boot.img`:

```bash
# 1. Bake the touch fix into your stock vendor_boot.img:
bash scripts/repack_vendor_boot.sh path/to/your_stock_vendor_boot.img

# 2. Flash the fixed vendor_boot to the active slot in fastbootd:
fastboot flash vendor_boot_a released/vendor_boot.img
```

#### How the Automated Repacker Fixes Touch:
1. **Compiles Driver Fix from Source**: Builds the updated Novatek driver directly from [`driver/`](driver/) against kernel symbols using Clang.
2. **Strips Debug Symbols**: Applies `llvm-strip --strip-unneeded` to minimize memory footprint.
3. **Unpacks Ramdisk**: Extracts `vendor_ramdisk/ramdisk.cpio` from your base `vendor_boot.img` using `magiskboot`.
4. **Replaces Touch Module**: Injects the fixed `nt36532.ko` into `lib/modules/` inside the ramdisk and regenerates the CPIO archive.
5. **Repacks & Signs**: Re-assembles `vendor_boot.img` with `magiskboot` and signs it using the committed public AVB test key (`Documentation/releases/testkey_rsa2048.pem`, `SHA256_RSA2048`).
6. **Optional Auto-Flash**: Append `--flash` while connected via ADB/fastbootd to flash directly to your device.

### 4. Rollback Procedure

If the device fails to boot:
1. Re-enter fastbootd.
2. Restore your stock boot backup:
   ```sh
   fastboot flash boot_a stock_boot.img
   fastboot reboot
   ```

---

## Building from Source

### Prerequisites

- Linux x86-64 or WSL 2 (Ubuntu 22.04+); keep source and output on native ext4, not `/mnt/c/`.
- Host packages: `bc bison flex libssl-dev libelf-dev libncurses-dev cpio kmod rsync python3 pahole ccache build-essential ca-certificates curl patch zip unzip xz-utils zstd tar gzip`

### Toolchain (Neutron Clang 06092026)

Release builds use the pinned [Neutron Clang](https://github.com/Neutron-Toolchains/clang-build-catalogue) `06092026` toolchain (LLVM 24.0.0git) with ThinLTO and ccache. Install the pinned archive and verify its SHA-256:

```bash
mkdir -p "$HOME/toolchains/neutron-clang"
archive="/tmp/neutron-clang-06092026.tar.zst"
curl --fail --show-error --location --retry 3 --retry-delay 5 \
  "https://github.com/Neutron-Toolchains/clang-build-catalogue/releases/download/06092026/neutron-clang-06092026.tar.zst" \
  -o "$archive"
echo "531083928c8e37f6b31e324dbfd0b5a8323f989b1c57ff2c1368b889b5b1bd30  $archive" | sha256sum -c -
tar --zstd -xf "$archive" -C "$HOME/toolchains/neutron-clang"
rm -f "$archive"
export PATH="$HOME/toolchains/neutron-clang/bin:$PATH"
```

### Build Commands

Run the 3-pass native build script to produce `Image` with 23 source-built MT6897 modules embedded (including `cpuqos_v3`, `mtk_gpu_qos`, `cpufreq_bouncing`, `powerhal_cpu_ctrl`, `fpsgo`, and `nt36532`). `task_turbo` and `mtk_gpufreq_wrapper` remain stock vendor modules.

```bash
export ARCH=arm64
export SUBARCH=arm64
export LOCALVERSION=+
export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@$(git log -1 --format=%ct)" '+%a %b %d %H:%M:%S UTC %Y')"
OUT=out scripts/build_aphelion_native.sh --target Image
```

Or build only the standalone kernel `Image` (no embedded MT6897 modules):

```bash
make ARCH=arm64 LLVM=1 O=out aphelion_defconfig
make ARCH=arm64 LLVM=1 O=out olddefconfig
make -j"$(nproc)" ARCH=arm64 LLVM=1 O=out Image
```

Optional debug compile gate (KASAN generic + UBSAN + lockdep + KUnit tests; standalone debug `Image`, no embedded modules or release artifacts):

```bash
OUT=out-debug scripts/build_debug_kernel.sh --clean
```

- **Toolchain enforcement:** CI downloads the pinned Neutron Clang `06092026` archive, verifies its SHA-256, checks that `clang --version` reports LLVM 24.0.0git, and uses separate toolchain/ccache/ThinLTO cache keys.
- **Configuration:** `arch/arm64/configs/aphelion_defconfig` is the build source of truth; `arch/arm64/configs/aphelion_release.config` is a preserved release snapshot that is not applied by any script or CI job. `arch/arm64/configs/aphelion_debug.config` is a merge fragment used only by the debug compile gate.
- **Signing keys:** Module signing uses the committed public test key `android/aphelion_test_module_signing_key.pem` (pinned via `CONFIG_MODULE_SIG_KEY`); local `boot.img` repacking uses `Documentation/releases/testkey_rsa2048.pem`. Both are public test keys, not secrets or production signing keys.
- **Automated builds:** [`.github/workflows/build.yml`](.github/workflows/build.yml) triggers on `workflow_dispatch`, `v*` tags, and pull requests targeting `aphelion-public` (default `flashable`; manual `image_only` also supported); plain branch pushes to `aphelion-public` do not trigger automatic builds. A parallel debug-config job compiles the KASAN/UBSAN/lockdep/KUnit configuration, KMI/CRC/vermagic are validated against `android/kmi_baseline_v1.9.0.*` before packaging, all actions are pinned by commit SHA, and `v*` tags publish a GitHub Release after the build and debug gates pass.
- **Object caching:** Intermediate `.o` files are preserved in `out/` for fast incremental rebuilds.

For detailed compilation instructions, see [Documentation/build.md](Documentation/build.md).

---

## Documentation Index

- [Architecture & Features](Documentation/features.md)
- [Changelog & Release History](CHANGELOG.md)
- [Build Guide & Toolchain](Documentation/build.md)
- [Flashing & Recovery](Documentation/flashing.md)
- [Release Notes & Keys](Documentation/releases/)

---

☕ Maintaining these builds takes time and late nights — if Aphelion helped you out, you can [buy Xeno2OP a coffee](https://buymeacoffee.com/Xeno2OP). Totally optional, always appreciated.
