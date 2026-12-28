# Aphelion Kernel Features & Custom Modifications

A catalog of the kernel, security, scheduler, memory, storage, networking, and MT6897-specific changes in Aphelion Kernel, verified against `arch/arm64/configs/aphelion_defconfig` and the in-tree source.

---

## 1. Kernel Baseline & Build Identity

- **Base tree:** Google Android Common Kernel (ACK) `android14-6.1-lts`, Linux **6.1.196** (`f7576cf5a`).
- **Release identity:** `CONFIG_LOCALVERSION="-aphelion-v1.9.0"` with `LOCALVERSION=+`; UTS release `6.1.196-aphelion-v1.9.0+`.
- **KMI baseline:** `android/kmi_baseline_v1.9.0.symvers` and `android/kmi_baseline_v1.9.0.vermagic`, validated with `scripts/validate_kmi.py` in CI and local release workflows.
- **Toolchain:** pinned Neutron Clang `06092026` (LLVM 24.0.0git) with ThinLTO (`CONFIG_LTO_CLANG_THIN=y`), ccache support, `-march=armv9-a`, and `-mtune=cortex-a715`.
- **KMI discipline:** exported structures remain compatible with Android 14 GKI; custom scheduler/task/network state is kept in existing padding or `ANDROID_KABI_RESERVE` fields, and `kernel/module/version.c` CRC/vermagic hooks are not used as a substitute for build-time KMI validation.

---

## 2. Root Solution, Hiding & Security

### BakaSU / ReSukiSU (`KernelSU` submodule)
- In-tree `KernelSU` submodule (`rt265/BakaSU`, merging upstream `Xeno761/BakaSU` `aphelion-main`) with `CONFIG_KSU=y` and `CONFIG_KSU_MULTI_MANAGER_SUPPORT=y`.
- **Dynamic UAPI negotiation (UAPI 3–7):** the driver probes manager APK payloads and negotiates a compatible UAPI version, including FinaSU UAPI 7 calls `KSU_IOCTL_GET_UID_POLICY_SNAPSHOT`, `KSU_IOCTL_GET_UID_POLICY_EVENT_FD`, and `KSU_IOCTL_CHECK_FASTBOOTD`.
- **FinaSU helpers:** `finasu_dynamic_manager`, `finasu_uts_view`, `finasu_mount_view_filter`, and `finasu_net_isolate`; modular `selinux_hide`, `module_blacklist`, and `preinit` support.
- **Built-in manager certificates:** BakaSU/ReSukiSU, Official KernelSU, KernelSU-Next (official + alt/debug key), FinaSU (plus dynamic manager), SukiSU-Ultra, MilkSU, and Wild KSU, plus a configurable generic dynamic manager. Certificate hashes live in `KernelSU/kernel/manager/manager_sign.h`.

### SUSFS v2.4.0
- Configured via `CONFIG_KSU_SUSFS=y`, `CONFIG_KSU_SUSFS_SUS_PATH=y`, `CONFIG_KSU_SUSFS_SUS_MOUNT=y`, `CONFIG_KSU_SUSFS_SUS_KSTAT=y`, `CONFIG_KSU_SUSFS_SPOOF_UNAME=y`, `CONFIG_KSU_SUSFS_ENABLE_LOG=y`, `CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y`, `CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y`, `CONFIG_KSU_SUSFS_OPEN_REDIRECT=y`, `CONFIG_KSU_SUSFS_SUS_MAP=y`, and `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y`.
- Provides kernel-side path/mount/kstat hiding, uname/cmdline spoofing, open redirects, symbol hiding, and priority/UID filtering hooks.

### NoMount, Baseband Guard & Re:Kernel
- **NoMount v2.4.0 (`CONFIG_NOMOUNT=y`):** self-contained VFS path redirection subsystem in `fs/nomount/`.
- **Baseband Guard (`CONFIG_BBG=y`):** LSM module compiled into `vmlinux` and enabled in `CONFIG_LSM` (`...,baseband_guard,bpf`), protecting modem/NVRAM/radio partitions from unauthorized userspace writes.
- **Re:Kernel 11.7 (`CONFIG_REKERNEL=y`):** Generic Netlink v1 protocol (`rekernel` family, `events` multicast group); passive until a compatible userspace client attaches. Legacy netlink and network-monitor modes are disabled.

### Exploit Mitigation
- **16-way SLAB cache randomization (`CONFIG_RANDOM_KMALLOC_CACHES=y`):** `RANDOM_KMALLOC_CACHES_NR=15` per-size caches plus the base cache, selected via caller-address hashing, without changing exported allocator ABI.
- **GKI KASAN parity:** `CONFIG_KASAN=y` + `CONFIG_KASAN_HW_TAGS=y` remain enabled in defconfig for struct-ABI compatibility; `kasan=off` in the built-in command line disables runtime tag checking.

---

## 3. Scheduling, Profiles & 144 Hz Responsiveness

### Adaptive Kernel Profiles (`/sys/kernel/aphelion_profile/`)
- `mode` accepts `battery`, `balanced` (boot default), `performance`, `gaming`, `reset`, or `default` (both reset to `balanced`), and numeric mode IDs `0..3`; `status` reports the live values.
- Profile writes invoke a blocking notifier chain consumed by `sugov_ext` and `ged`, in addition to the core sysctl/PELT updates:

| Mode | PELT half-life (multiplier) | `vfs_cache_pressure` | `vmstat` interval | `dirty_writeback_interval` | `sugov_ext` margins (lit/big/prime) | GED DCS |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `battery` (0) | 32 ms (1) | 80 | 30 s | 30 s | 10 / 15 / 18% | ON |
| `balanced` (1) | 16 ms (2) | 50 | 20 s | 15 s | 15 / 20 / 23% | ON |
| `performance` (2) | 8 ms (4) | 35 | 20 s | 5 s | 20 / 23 / 25% | OFF |
| `gaming` (3) | 8 ms (4) | 25 | 20 s | 5 s | 25 / 25 / 25% | OFF |

### BORE & CFS Tuning
- **BORE (Burst-Oriented Response Enhancer), weight-based 5.1.0 logic (`CONFIG_SCHED_BORE=y`):** burst-aware CFS weighting with KMI-safe storage in existing `sched_entity` padding; runtime switchable via `sched_bore=0`.
- **144 Hz CFS defaults:** `sysctl_sched_latency=4 ms`, `sysctl_sched_min_granularity=0.5 ms`, `sysctl_sched_wakeup_granularity=0.5 ms`, `sysctl_sched_migration_cost=0.3 ms`.
- **`CACHE_HOT_BUDDY` disabled** in `kernel/sched/features.h`; optional `cpufreq_bouncing` module defaults to `enable=0`.
- **PELT multiplier:** `sysctl_sched_pelt_multiplier` is driven by `aphelion_profile` (default `2` = 16 ms half-life; `4` in performance/gaming).

### Cpuidle & Optional Modules
- **TEO governor with utilization awareness** (`drivers/cpuidle/governors/teo.c`) selected by `cpuidle.governor=teo` on the built-in command line.
- **`cpufreq_bouncing`:** bounded anti-bounce down-rate hold window, opt-in (`enable=0`).
- **Architecture:** `clear_page()` aligned and `arch/arm64/lib/copy_page.S` synced from Linux `v6.12` (hardware-prefetch NOP handling removed).

---

## 4. Memory, ZRAM & Compression

### In-Kernel ZRAM & ContPTE
- **Monolithic drivers:** `CONFIG_ZRAM=y` and `CONFIG_ZSMALLOC=y` built into `vmlinux`, with `CONFIG_ZRAM_MULTI_COMP=y` and `CONFIG_ZRAM_WRITEBACK=y`.
- **64 KB contiguous PTEs (`CONFIG_ARM64_CONTPTE=y`):** includes the `CVE-2026-99875` and `CVE-2026-43486` fixes in `arch/arm64/mm/contpte.c`.

### Async Offloads & Reclaim
- **`kcompressd`:** async ZRAM compression/writeback offload for kswapd, tunable via `/proc/sys/vm/kcompressd` (default `24`, range `0..256`), with the writeback/lock/reclaim race fixed by dedicated bio submission.
- **`kshrink_slabd`:** global direct-slab reclaim offloaded to a kthread running off the highest-indexed Prime core.
- **`le9uo` working-set protection:** `/proc/sys/vm/anon_min_ratio` (default `15`), `clean_low_ratio` (default `10`), and `clean_min_ratio` (default `3`); applies urgent-priority and swap-unavailable guards.
- **KSM `smart_scan`:** exponential-backoff deduplication scan, default `1` (`/sys/kernel/mm/ksm/smart_scan`).

### ZRAM Compression Stack
- **Default compressor:** **LZ4KD** (`CONFIG_ZRAM_DEF_COMP="lz4kd"`), with **LZ4KDR 1.5** (`CONFIG_CRYPTO_LZ4KDR=y`, 2 KB `kmalloc` hash table) selectable as an alternative.
- **Also available:** LZ4, LZ4HC, LZO, and **ZSTD 1.5.7** (`lib/zstd` upgraded from `1.4.10`, Linux `v6.15` source with `-O3`).
- **ZRAM-IR 1.4:** immediate multi-compressor recompression, default `1`, range `0..3` at `/proc/sys/vm/zram_recomp_immediate`.
- **ARM64 NEON LZ4:** LZ4 `1.11.1` with `lz4armv8.S`/`lz4accel.o` decompression, guarded by `may_use_simd()`.

### THP & VM Watermarks
- **Transparent Huge Pages:** built-in command line requests `transparent_hugepage=madvise`; `setup_transparent_hugepage()` keeps `madvise` active even if a GKI bootloader appends `transparent_hugepage=never`, while sysfs writes remain possible.
- **Defaults:** `watermark_boost_factor=0`, `watermark_scale_factor=40`, `compaction_proactiveness=0`.

---

## 5. Native MT6897 Stack, GPU & Touch

### Embedded Native Modules
The 3-pass build (`scripts/build_aphelion_native.sh`) builds, audits, signs with the pinned module key, strips, and zstd-compresses **23** modules into the boot `Image`:

`cpufreq_sugov_ext`, `cpufreq_bouncing`, `cpuqos_v3`, `load_track`, `uload_ind`, `extend_reclaim`, `scheduler`, `lenovohyperSched`, `mtk_core_ctl`, `powerhal_cpu_ctrl`, `mtk_perf_common`, `touch_boost`, `mtk_cm_mgr`, `mtk_cm_mgr_mt6897`, `mtk_qos`, `mtk_gpu_hal`, `mtk_gpu_qos`, `ged`, `mali_kbase_mt6897_r44`, `mtk_fpsgo`, `fpsgo`, `frs`, `nt36532`.

- `aphelion_native` substitutes matching staged modules inside `load_module()` while preserving vendor load order/signatures and falling back to stock on failure. Runtime overrides: `aphelion.native_mods=0`, `aphelion.native_mods_exclude=<comma list>`.
- `task_turbo.ko` and `mtk_gpufreq_wrapper.ko` remain stock vendor modules.
- Each module is checked by `scripts/audit_native_mod.py` against stock ABI/kCFI manifests (`drivers/misc/aphelion_mtk/stock_mt6897_abi.json` or local stock `.ko` files).

### Mali-G615 `r44p1`
- Release build for MT6897 (`CONFIG_MALI_DEBUG := n`; `DIAGNOSIS_MODE` and `POWER_TRANSITION_TIMEOUT_DEBUG` trimmed; `CONFIG_MALI_MTK_MEMORY_DEBUG := y` restored by the v1.9.0 hotfix).
- Enabled `CONFIG_MALI_MTK_ADAPTIVE_POWER_POLICY := y`, `CONFIG_MALI_MTK_GLB_PWROFF_TIMEOUT := y`, and experimental `CONFIG_MALI_MTK_GPU_DVFS_ASYNC := y` (restored by the v1.9.0 hotfix after fixing the 1000x global-poweroff timeout bug).

### `powerhal_cpu_ctrl` & FPSGO Telemetry
- Fixed `freq_qos_add_request()` return-value checks (`>= 0`) in `powerhal_cpu_ctrl` and FPSGO paths, avoiding live `kernel/power/qos.c` `WARN()` splats.
- Edge-triggered ADPF `<80%` headroom gating forwards the first under-target work report and suppresses consecutive duplicates.
- Read-only `/proc/fpsgo_aphelion` exposes render-slot/EMA quota telemetry.

### Novatek NT36532 Touch & Stylus (`driver/nt36xxx.c`)
- Wake diag-mode reset sequence (`TEST_MODE_2 → NORMAL_MODE → HOST_READY`), activity-gated ReK (event-driven by default with `rek_interval_ms=0`; optional periodic `rek_interval_ms` 10000–86400000 ms, 250 ms idle gap, 25 s minimum spacing, palm rejection preserved), and pen-exit refresh (`nvt_rek_schedule(250)`).
- Releases stuck touch contacts/pen after 3 consecutive awake `XFER_ERROR` frames.
- Controller health watchdog (`NVT_HEALTH_*`) with root-only `/proc/nvt_health` diagnostics; `CHECK_PEN_DATA_CHECKSUM=0` is retained.
- RT SPI message pump via `master->rt = true` in `drivers/spi/spi-mt65xx.c`.

---

## 6. Filesystems, Storage & I/O

- **ADIOS I/O scheduler:** `CONFIG_MQ_IOSCHED_ADIOS=y` and default MQ scheduler `CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y`.
- **F2FS `critical_task_priority`:** `/sys/fs/f2fs/<disk>/critical_task_priority`, requires `CAP_SYS_NICE`, accepts priority `100..139`, and protects updates with `s_umount` trylock.
- **ACK 6.1.196 fixes included in base:** EROFS buffer resize fix and RCU lazy shrink underflow fix.
- **UFS tuning:** WriteBooster flush threshold `UFS_WB_BUF_REMAIN_PERCENT(40)` and default `clk_gating.delay_ms=20`.
- **NTFS3 (`CONFIG_NTFS3_FS=y`):** Paragon NTFS with `CONFIG_NTFS3_LZX_XPRESS=y`, 64-bit clusters, and POSIX ACLs.
- **tmpfs:** `CONFIG_TMPFS_XATTR=y` and `CONFIG_TMPFS_POSIX_ACL=y`; EROFS, F2FS, ext4, and exFAT remain enabled.

---

## 7. Networking, Crypto & Gaming

### Networking
- **TCP congestion control:** BBRv3 default (`CONFIG_DEFAULT_BBR=y`, `CONFIG_TCP_CONG_BBR=y`); CUBIC, HTCP, and DCTCP also built in.
- **Opt-in TCP PLB:** `/sys/module/tcp_bbr/parameters/plb_enabled` defaults to `0`; state is stored in `tcp_sock::android_kabi_reserved1` (no struct-size/KMI change). Additional tunables: `plb_cong_thresh`, `plb_rehash_rounds`, `plb_idle_rehash_rounds`, `plb_suspend_rto_sec`.
- **Defaults:** `TFO=3` (`sysctl_tcp_fastopen = TFO_CLIENT_ENABLE | TFO_SERVER_ENABLE`), `sysctl_tcp_mtu_probing=1`; `FQ` and `CAKE` built in.
- **Tunnels:** WireGuard (`CONFIG_WIREGUARD=y`) and AmneziaWG (`CONFIG_AMNEZIAWG=m`).
- **Netfilter/NAT:** IPv6 NAT + masquerade, nftables (inet/IPv4/IPv6, `NFT_CT`, NAT/masq/redirect/limit/reject), Docker matchers (`ADDRTYPE`, `LOG`, `RECENT`), IPSet (`hash:ip`, `hash:net`, `xt_set`).

### Crypto
- ARM64 Crypto Extensions: `CONFIG_CRYPTO_AES_ARM64_CE_CCM=y`, `CONFIG_CRYPTO_SHA1_ARM64_CE=y`, `CONFIG_CRYPTO_SHA3_ARM64=y`, and `CONFIG_CRYPTO_NHPOLY1305_NEON=y`.

### Windows NT Gaming (NTSYNC)
- **NTSYNC (`CONFIG_NTSYNC=y`):** `/dev/ntsync` exposes Windows NT synchronization primitives (mutexes, semaphores, events) in-kernel for Wine/Proton/Winlator/Mobox, registered with world-accessible mode `0666`.

---

## 8. Containers, Namespaces, USB & Power

### Container & Userspace Support
- **System V IPC (`CONFIG_SYSVIPC=y`)** for message queues, semaphores, and shared memory.
- **Cgroups:** `CONFIG_CGROUP_DEVICE=y` and `CONFIG_CGROUP_PIDS=y`, plus the standard cgroup hierarchy.
- **Namespaces:** `CONFIG_UTS_NS=y`, `CONFIG_IPC_NS=y`, `CONFIG_USER_NS=y`, `CONFIG_PID_NS=y`, and `CONFIG_NET_NS=y`.
- **Seccomp:** `CONFIG_SECCOMP=y` and `CONFIG_SECCOMP_FILTER=y`.
- **Virtual networking:** `CONFIG_MACVLAN=y` and `CONFIG_VETH=y`.
- **devtmpfs:** `CONFIG_DEVTMPFS=y` with automatic mounting disabled (`CONFIG_DEVTMPFS_MOUNT` unset).

### USB & Standby
- USB storage, USB serial (`CONFIG_USB_SERIAL=m`), USB Ethernet (`RNDIS_HOST`, `CDC_NCM`, `CDCETHER`, `AX88179_178A`, `AQC111`, etc.), USB video class (`CONFIG_USB_VIDEO_CLASS=y`), and USBIP (`vhci-hcd`/host modules).
- `CONFIG_SUSPEND_SKIP_SYNC=y` enables runtime control through `/sys/power/sync_on_suspend`.
- **Boeffla-style wakelock blocker:** opt-in RCU list at `/sys/class/misc/boeffla_wakelock_blocker/wakelock_blocker`, empty by default.

---

## 9. Controller Feedback & Input

- **Xbox:** `CONFIG_JOYSTICK_XPAD_FF=y` and `CONFIG_JOYSTICK_XPAD_LEDS=y`.
- **Nintendo:** `CONFIG_NINTENDO_FF=y`.
- **Logitech:** `CONFIG_LOGITECH_FF=y` and `CONFIG_LOGIRUMBLEPAD2_FF=y` (plus other Logitech FF drivers).
- **PlayStation/Sony:** stock DualShock/DualSense driver support retained.

---

## 10. Debug Tax & Kernel Command Line

- **Disabled in `aphelion_defconfig`:** `CONFIG_UBSAN`, `CONFIG_ZERO_CALL_USED_REGS`, `CONFIG_SLUB_DEBUG`, `CONFIG_WQ_WATCHDOG`, `CONFIG_PM_DEBUG`, `CONFIG_DEBUG_MEMORY_INIT`, `CONFIG_INIT_ON_ALLOC_DEFAULT_ON`, and `CONFIG_INIT_ON_FREE_DEFAULT_ON`.
- **Retained in release defconfig:** `CONFIG_KASAN=y` / `CONFIG_KASAN_HW_TAGS=y` (runtime disabled by `kasan=off`), `CONFIG_KUNIT=y` with `CONFIG_KUNIT_TEST` unset, `CONFIG_PAGE_OWNER=y`, `CONFIG_PER_VMA_LOCK_STATS=y`, `CONFIG_SCHEDSTATS=y`, and `CONFIG_FTRACE=y`.
- **Built-in `CONFIG_CMDLINE`:**
  ```text
  console=ttynull stack_depot_disable=on workqueue.power_efficient=1 kfence.sample_interval=0 rcutree.jiffies_till_first_fqs=16 rcutree.jiffies_till_next_fqs=16 rcutree.enable_rcu_lazy=1 transparent_hugepage=madvise kvm-arm.mode=protected bootconfig ioremap_guard cpuidle.governor=teo kasan=off
  ```
- `CONFIG_PANIC_ON_OOPS` is not set; no `panic=` value is forced in `CONFIG_CMDLINE`.
