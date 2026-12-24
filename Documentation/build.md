# Aphelion Kernel Build Guide

## 1. Prerequisites & Environment

- **Host OS:** Windows with WSL 2 (Ubuntu 22.04+) or Linux x86-64.
- **Filesystem Rule:** All kernel sources and compilation output directories MUST reside on native ext4 (for example `$HOME/Aphelion-Kernel` and `$HOME/Aphelion-Kernel-out`). Never compile across `/mnt/c/`.
- **Toolchain:** [Neutron Clang](https://github.com/Neutron-Toolchains/clang-build-catalogue) release `06092026` (LLVM 24.0.0git, built from LLVM main with LTO/Polly/PGO/BOLT/O3), installed at `~/toolchains/neutron-clang`. Do not substitute another compiler for release builds.
- **Kernel baseline:** Linux `6.1.195`, arm64 GKI/ACK (`android14-6.1-lts`) tree. `KernelSU` (BakaSU) is the only git submodule pinned in `.gitmodules`; `Baseband-guard` is vendored in-tree.

Install the pinned Neutron Clang toolchain (archive SHA-256 `531083928c8e37f6b31e324dbfd0b5a8323f989b1c57ff2c1368b889b5b1bd30`):

```bash
mkdir -p "$HOME/toolchains/neutron-clang"
archive="/tmp/neutron-clang-06092026.tar.zst"
curl --fail --show-error --location --retry 3 --retry-delay 5 \
  "https://github.com/Neutron-Toolchains/clang-build-catalogue/releases/download/06092026/neutron-clang-06092026.tar.zst" \
  -o "$archive"
echo "531083928c8e37f6b31e324dbfd0b5a8323f989b1c57ff2c1368b889b5b1bd30  $archive" | sha256sum -c -
tar --zstd -xf "$archive" -C "$HOME/toolchains/neutron-clang"
rm -f "$archive"
```

## 2. Deterministic Build Identity and Vermagic

The current Aphelion release identity is:

```text
UTS_RELEASE = 6.1.195-aphelion-v1.9.0-nightly+
vermagic    = 6.1.195-aphelion-v1.9.0-nightly+ SMP preempt mod_unload modversions aarch64
```

`CONFIG_LOCALVERSION` in `arch/arm64/configs/aphelion_defconfig` is
`"-aphelion-v1.9.0-nightly"` and `CONFIG_LOCALVERSION_AUTO` is not set.
`scripts/setlocalversion` appends `CONFIG_LOCALVERSION` followed by the
`LOCALVERSION` make variable. Always build with:

```bash
export LOCALVERSION=+
```

Setting `LOCALVERSION=+` produces the trailing `+` and suppresses the git
`scm_version` suffix that `scripts/setlocalversion` would otherwise derive
from tags/commits. Leaving `LOCALVERSION` unset is not deterministic, and
setting it to an empty string removes the `+` and causes vermagic/CRC drift
against the known-good baseline.

The build must also use a non-empty, deterministic timestamp; an empty
`KBUILD_BUILD_TIMESTAMP` makes `init/Makefile` fall back to the current clock
time. CI and `scripts/build_and_release.sh` derive it from the checked-out
commit committer time:

```bash
commit_epoch="$(git log -1 --format=%ct)"
export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@${commit_epoch}" '+%a %b %d %H:%M:%S UTC %Y')"
```

CI builds with `KBUILD_BUILD_USER=xenoop`, `KBUILD_BUILD_HOST=aphelion` and
`TZ=UTC`; `scripts/build_and_release.sh` uses `builder`/`wsl`. Both values
appear in the kernel version banner, so match them if you need byte-identical
output.

Do not enable unsafe ccache sloppiness settings such as `file_macro`,
`time_macros`, `include_file_mtime` or `include_file_ctime`; CI and
`scripts/build_and_release.sh` both reset sloppiness to empty and keep only
compression enabled.

### Module Signing Key

`CONFIG_MODULE_SIG_KEY` is pinned to the committed public test key
`android/aphelion_test_module_signing_key.pem` (RSA 4096, self-signed X.509,
CN `Aphelion test module signing key (public test key, not a secret)`,
SHA-256 `257a582353e161c98e56b1de5528d92ddd250a9f03af00dee28f93c683db572e`).
Kernel's default `certs/signing_key.pem` is generated fresh on every clean
build, which changes the embedded certificate and module signatures between
builds. The pinned key removes that per-build key generation from the
reproducibility surface. Like the AVB test key
`Documentation/releases/testkey_rsa2048.pem`, it is deliberately public and
non-secret and provides no authenticity guarantee; never use it for
production signing.

Kbuild extracts `${OUT}/certs/signing_key.x509` from the configured PEM during
Pass 1. `scripts/build_aphelion_native.sh` resolves `CONFIG_MODULE_SIG_KEY`
(source-tree-relative, output-tree-relative or absolute), signs every Pass 2
module with that key and extracted certificate, and fails if the configured
key, certificate or `scripts/sign-file` is missing.

## 3. Compilation Commands

The primary build is the 3-pass native module workflow
(`scripts/build_aphelion_native.sh`), which produces an `Image` with all 6
source-built MT6897 modules embedded (boot.img-only, no vendor_boot/vendor_dlkm
edits):

```bash
export ARCH=arm64
export SUBARCH=arm64
export LOCALVERSION=+
export PATH="$HOME/toolchains/neutron-clang/bin:$PATH"
commit_epoch="$(git log -1 --format=%ct)"
export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@${commit_epoch}" '+%a %b %d %H:%M:%S UTC %Y')"
export KBUILD_BUILD_USER=builder
export KBUILD_BUILD_HOST=wsl
OUT=out scripts/build_aphelion_native.sh --target Image
```

The three passes are:

1. **Pass 1:** Configure and build base `vmlinux.o` + `Module.symvers` with
   `CONFIG_APHELION_NATIVE_MODS=y` and an empty embedded-module directory.
2. **Pass 2:** Build the 12 replacement modules out-of-tree against Pass 1 —
   `cpufreq_sugov_ext`, `scheduler`, `mtk_core_ctl`, `touch_boost`,
   `mtk_cm_mgr`, `mtk_cm_mgr_mt6897`, `mtk_qos`, `ged`,
   `mali_kbase_mt6897_r44`, `mtk_fpsgo`, `frs`, `nt36532` — then audit each
   module against the stock Lenovo
   6.1.138 ABI manifest (`drivers/misc/aphelion_mtk/stock_mt6897_abi.json`)
   via `scripts/audit_native_mod.py`, strip debug info, sign with the
   configured `CONFIG_MODULE_SIG_KEY`/`certs/signing_key.x509`, and compress
   with `zstd -19`.
3. **Pass 3:** Re-link `vmlinux` + the requested target (`Image`) with
   `CONFIG_APHELION_NATIVE_MODS_DIR` pointing at the staged `.ko.zst` files.
   The script fails if the resulting `Image` exceeds 65,011,712 bytes (safe
   threshold for the 64 MiB boot partition).

Optional environment variables: `OUT`, `JOBS`, `DEFCONFIG`, `STOCK_MODS`
(directory of stock `.ko` files for local ABI audits instead of the manifest),
`VENDOR_SYMVERS`, `ABI_MANIFEST`, `THINLTO_CACHE_DIR`, `CC`, `LLVM_BIN`.

`scripts/build_and_release.sh` is a local release helper. It invokes plain
`make ... Image` (not the 3-pass script), runs
`scripts/audit_vendor_symbols.py` against local stock vendor module trees,
repacks a stock `boot.img` template with `magiskboot`/`avbtool`
(`SHA256_RSA2048`, 64 MiB partition), verifies it with `avbtool verify_image`,
and copies `boot.img`/`Image`/config into a release directory without deleting
existing files. Paths default to the repository layout and can be overridden
via environment variables: `KERNEL_DIR`, `PROJECT_ROOT`, `OUT_DIR`,
`RELEASE_DIR`, `BOOT_TEMPLATE`, `KEY_FILE`, `CLANG_DIR`, `STOCK_MODULES_ROOT`
and `APHELION_MODULE_DIRS` (colon-separated stock vendor module directories).
`scripts/repack_vendor_boot.sh` accepts the same layout variables plus `ADB`
and `CLANG_DIR`.

To build only the standalone kernel `Image` (no embedded MT6897 modules):

```bash
make ARCH=arm64 LLVM=1 O=out aphelion_defconfig
make ARCH=arm64 LLVM=1 O=out olddefconfig
make -j"$(nproc)" ARCH=arm64 LLVM=1 O=out Image
```

`aphelion_defconfig` is the build source of truth. `aphelion_release.config` is
preserved in-tree but is not applied or validated by any script or CI job. CI
explicitly verifies these config invariants after `olddefconfig`:
`CONFIG_MODULES=y`, `CONFIG_MODVERSIONS=y`, `CONFIG_APHELION_NATIVE_MODS=y`,
`CONFIG_SMP=y`, `CONFIG_PREEMPT_BUILD=y`, `CONFIG_MODULE_UNLOAD=y`,
`CONFIG_MODULE_SIG_SHA1=y`, `CONFIG_MODULE_SIG_HASH="sha1"`,
`CONFIG_MODULE_SIG_KEY="android/aphelion_test_module_signing_key.pem"` and
`CONFIG_RANDSTRUCT_NONE=y`; `CONFIG_ZERO_CALL_USED_REGS`, `CONFIG_SLUB_DEBUG`,
`CONFIG_WQ_WATCHDOG`, `CONFIG_PM_DEBUG` and `CONFIG_LOCALVERSION_AUTO` must be
disabled; and `CONFIG_LOCALVERSION` must match the value in
`arch/arm64/configs/aphelion_defconfig`.

### Debug Configuration Compile Gate

`scripts/build_debug_kernel.sh` builds a standalone debug kernel to catch
compile/link regressions in sanitizer and locking instrumentation without
changing the release defconfig:

```bash
export PATH="$HOME/toolchains/neutron-clang/bin:$PATH"
OUT=out-debug scripts/build_debug_kernel.sh --clean
```

It applies `arch/arm64/configs/aphelion_debug.config` to `aphelion_defconfig`,
verifies the resolved fragment settings and `CONFIG_LOCKDEP=y`, and builds
`Image`. It does not embed MT6897 native modules or produce release artifacts.
`--config-only` resolves and checks the config without compiling the kernel.
Optional environment variables: `OUT` (default `out-debug`), `JOBS`,
`DEFCONFIG`, `DEBUG_FRAGMENT`, `CC`, `LLVM_BIN`.

### Field Diagnostics and Lab Profiles

For a device investigation, start with the MT6897 native build's field
profile. It uses `out-diagnostics-native/` by default and refuses to reuse an
existing non-diagnostics `.config`. To configure and verify without building:

```bash
scripts/build_aphelion_native.sh --diagnostics --config-only
```

To build an `Image` with the native MT6897 modules (not a flashable package):

```bash
scripts/build_aphelion_native.sh --diagnostics --target Image
```

The field profile retains the release HW-tag KASAN/KFENCE modes and adds
boot-time tracing, PM diagnostics, and workqueue stall reporting.
Kprobes/uprobes and the existing raw syscall, sched, block and MMC events remain
available. Per-syscall events, legacy `blktrace`, function/graph and latency
tracers, trace snapshots, printk indexing and stack build IDs stay in the lab
profile because they change module-facing structures or exported CRCs.
Hung tasks are reported after 5 seconds by default; the profile does not
request panics on hung tasks, soft lockups or oopses. ARM64 in this tree does
not provide the Kconfig capability for the generic hard-lockup detector.
This does not change or identify the vendor watchdog behavior.

Tracefs events/tracers still need to be selected at runtime with permissions
provided by the ROM. The existing FUSE vendor hooks are **not** regular
tracefs events: this configuration does not add enqueue/fetch/complete events
or associate a blocked syscall with a specific FUSE connection. Existing
`block`, `mmc`, `f2fs`, `sched`, `binder`, `power`, `rcu`, and syscall events
can be selected for correlation. Keep high-volume tracers off until needed.

For ramoops, the field profile enables dynamic debug in `ram.c` and
`ram_core.c` only and enlarges the volatile printk ring. Global dynamic debug
is lab-only because it changes the exported EHCI host layout. The field
profile leaves the persistent RAM layout and dump-reason policy
unchanged. For a controlled boot, select the existing header recovery messages
with the kernel parameter `dyndbg="file fs/pstore/ram_core.c +p"`; a `loglevel=8`
override allows debug messages through to consoles. The lab-only `PSTORE_FTRACE`
option also needs a nonzero ramoops ftrace region and an explicit enable to
record; neither is supplied here.
A normal reboot does not necessarily create `dmesg-ramoops`. To test the
shutdown dump path separately, use `ramoops.max_reason=4` for a controlled
boot; this includes shutdown dumps without resizing the RAM region. A hard
reset that bypasses the kernel dump path still cannot trigger one, and Linux
cannot recover RAM erased by firmware or lost during reset.

For lab use, layer generic KASAN, UBSAN, lockdep/lock statistics, atomic-sleep
checks, debug objects, VM/allocator checks, and KUnit on top of field tracing:

```bash
scripts/build_debug_kernel.sh --diagnostics --config-only
```

For race detection, use KCSAN **instead of** KASAN (separate output):

```bash
scripts/build_debug_kernel.sh --diagnostics --kcsan --config-only
```

Omit `--config-only` to compile a **standalone** lab `Image`. Kmemleak,
page owner and KUnit are built in but remain opt-in (`kmemleak=on`,
`page_owner=on`, `kunit.enable=1`, respectively). Intentional fault injection,
panic-on-stall and boot-time stress tests are not enabled by these profiles.
Changing instrumentation can alter timing and kernel data structures.
Validate KMI and stock-module compatibility before device use; do not use the
standalone lab image as a replacement for the device build. Do not share
output directories across profiles.

## 4. Incremental Acceleration

- **Kbuild `.o` Preservation:** Intermediate `.o` and `.cmd` object files are preserved in `out/` (or `$OUT`). Incremental builds are much faster.
- **ccache:** Local releases use `~/.ccache` (40 GB default) with compression and no sloppiness flags. GitHub Actions defaults to a 5 GB ccache cap (configurable `1`–`8` GiB) to stay within the 10 GB total repository cache limit alongside the pinned toolchain and ThinLTO caches.

## 5. KMI, CRC and Vermagic Validation

The 3-pass build script audits each of the 6 embedded modules during Pass 2
with `scripts/audit_native_mod.py` (kCFI, consumed exports and import
namespace checks against the stock ABI manifest or local stock `.ko` files).

`scripts/validate_kmi.py` is a standalone, read-only validation tool for
checking a full build's KMI metadata. The GitHub Actions `build` job invokes
it after the unified build and before packaging/upload (see Section 6). For
local builds, run it manually against `out/` before packaging or releasing.
Pinned read-only baselines in `android/`:

- `android/kmi_baseline_v1.9.0-nightly.symvers` — `vmlinux.symvers` baseline
  for `6.1.195-aphelion-v1.9.0-nightly+` (16,366 symbols; SHA-256
  `90257ec5499c8566210f9b99ba51f84928a44ca0b4d6bfefc31dfaf7f8ea67c8`).
- `android/kmi_baseline_v1.9.0-nightly.vermagic` — vermagic line
  (`6.1.195-aphelion-v1.9.0-nightly+ SMP preempt mod_unload modversions aarch64`;
  SHA-256 `0f53532d45c696d383f990babe5aa1ffdd1d4ef944e388e0b18eaaa33a65b330`).
- `android/kmi_baseline_v1.8.0.symvers` and `.vermagic` — historical v1.8.0
  (`6.1.183-aphelion-v1.8.0+`) baselines retained for reference only.
- `android/abi_gki_aarch64` and `android/abi_gki_aarch64_mtk` — KMI symbol lists.
- `android/abi_gki_aarch64.stg` — ABI STG used for symbol presence reporting.

CI invokes `scripts/validate_kmi.py` with `--baseline`,
`--vmlinux-symvers`, `--allow-deferred-module-symbols`, `--config`, `--kmi`,
`--stg`, `--utsrelease`, `--expected-release`, `--baseline-vermagic` and
`--image`. It enforces:

1. Every baseline exported symbol and CRC matches the new `vmlinux.symvers`
   (including `module_layout`; baseline CRC `0x5dea4f79`).
2. All KMI symbols are present in the build's exports. With
   `--allow-deferred-module-symbols` (the 3-pass build does not build in-tree
   modules), `arc4_crypt`, `arc4_setkey` and `hci_cmd_sync_status` are
   reported as deferred module-provided symbols; the remaining 3,703 KMI
   symbols must resolve from `vmlinux`. Passing `--module-symvers` and/or
   `--modules-dir` instead validates module exports and every built `.ko` for
   expected `vermagic=` in `.modinfo` and `__versions` with
   `CONFIG_MODVERSIONS=y`.
3. Computed vermagic from `.config` + `utsrelease`/`--expected-release` matches
   the baseline, and the `Image` banner/UTS_RELEASE strings match.
4. All KMI symbols exist in the STG. STG CRC equality is reported for
   diagnostics (`--stg-crc-mode report`) but not enforced because the
   known-good Aphelion baseline itself differs from the AOSP STG CRCs
   (1,148 of 3,703 KMI CRCs match); baseline CRC equality is the authoritative
   compatibility gate.

`kernel/module/version.c` has permissive hooks (`check_version`,
`check_modstruct_version`, `same_magic`; empty `module_layout`). They mask CRC
and vermagic drift at module load time, so build-time validation is mandatory
and these hooks must not be weakened or used as an alternative to preserving
`ANDROID_KABI_USE`/genksyms compatibility.

## 6. GitHub Actions Remote Build

Workflow: `.github/workflows/build.yml`.

Triggers:

- `workflow_dispatch` — manual build with the inputs below.
- `push` of tags matching `v*` — full `flashable` build and `debug-config`
  gate, plus GitHub Release publication after both succeed.
- `pull_request` targeting `aphelion-public` — full `flashable` build and
  `debug-config` gate.
- Branch pushes to `aphelion-public` (without a `v*` tag) do **not** trigger
  CI automatically.

Tag-push and pull-request runs ignore the manual-only inputs: `mode` defaults
to `flashable` and `ccache_max_gib` defaults to `5`. Checkout uses `inputs.ref`
when supplied, otherwise the pull-request head SHA, otherwise the pushed tag
commit or selected commit SHA. Top-level repository permissions remain read-only
(`contents: read`); only the tag-triggered `release` job receives
`contents: write` and `actions: read`. No repository secrets or private keys
are used; the `release` job uses the workflow's automatic `GITHUB_TOKEN`.
Public repository runs, logs and artifacts are publicly visible. The only
signing material committed to the repository consists of deliberately public
test keys (Section 2 and `Documentation/releases/testkey_rsa2048.pem`).

### Inputs

- `ref` — branch, tag or commit to build (blank = selected workflow branch).
- `mode` — one of:
  - `flashable` (default) — 3-pass build with embedded modules plus kernel-only AnyKernel3 ZIP.
  - `image_only` — 3-pass build only; raw `Image` artifact without the AnyKernel3 ZIP.
- `ccache_max_gib` — integer `1`–`8`, default `5`.

### Jobs and verification

- **lint job** (`ubuntu-24.04`): installs `shellcheck` and pinned `actionlint
  v1.7.7` (archive SHA-256
  `023070a287cd8cccd71515fedc843f1985bf96c436b7effaecce67290e7e0757`), runs
  `actionlint -shellcheck=shellcheck .github/workflows/build.yml`, shellchecks
  `scripts/build_anykernel_zip.sh`, `scripts/build_aphelion_native.sh`,
  `scripts/build_and_release.sh`, `scripts/build_debug_kernel.sh`,
  `scripts/gen_aphelion_native_mods.sh` and
  `scripts/repack_vendor_boot.sh`, and byte-compiles `scripts/audit_native_mod.py`,
  `scripts/audit_vendor_symbols.py`, `scripts/check_vendor_module_crcs.py`,
  `scripts/extract_vendor_symvers.py`, `scripts/test_multi_manager.py` and
  `scripts/validate_kmi.py`.
- **build job** (`ubuntu-24.04`, `needs: lint`, 240 min timeout):
  - Checks out source with `fetch-depth: 0` and `submodules: recursive`.
  - Validates `mode` and `ccache_max_gib`, computes commit committer time into
    `SOURCE_DATE_EPOCH` and `KBUILD_BUILD_TIMESTAMP`, and records build
    metadata in `ci-out/logs/build-info.txt`.
  - Removes `/usr/share/dotnet`, `/opt/ghc` and CodeQL from the runner only
    when free disk space on `/` is below 25 GB.
  - Installs build dependencies (`bc bison flex libssl-dev libelf-dev
    libncurses-dev cpio kmod rsync python3 pahole ccache build-essential
    ca-certificates curl patch zip unzip xz-utils zstd tar gzip`).
  - Restores or downloads the pinned Neutron Clang `06092026` toolchain
    (verifying SHA-256
    `531083928c8e37f6b31e324dbfd0b5a8323f989b1c57ff2c1368b889b5b1bd30`),
    verifies the key tools (`clang`, `clang++`, `ld.lld`, `lld`, `llvm-ar`,
    `llvm-nm`, `llvm-objcopy`, `llvm-objdump`, `llvm-readobj`, `llvm-readelf`,
    `llvm-strip`) and that `clang --version` reports
    `Neutron clang version 24.0.0git`, then saves the toolchain cache.
  - Restores ccache and ThinLTO caches keyed by runner OS/arch, toolchain tag
    and `aphelion_defconfig` hash; configures ccache cap/compression with empty
    sloppiness; computes `BUILD_JOBS` from CPU count and available memory; adds
    a 4 GB swapfile when RAM is under 12 GB and no swap exists.
  - Configures `aphelion_defconfig` + `olddefconfig` + `syncconfig`, asserts
    the config invariants listed in Section 3, and derives `EXPECTED_RELEASE`
    via `make kernelrelease` and `EXPECTED_VERMAGIC` as `${EXPECTED_RELEASE}
    SMP preempt mod_unload modversions aarch64`.
  - Runs `scripts/build_aphelion_native.sh --target Image` with
    `CC="ccache clang"`, `THINLTO_CACHE_DIR` and `JOBS`/`PAHOLE_JOBS`.
  - Runs `scripts/validate_kmi.py` against the pinned v1.9.0-nightly baseline
    with `--allow-deferred-module-symbols`, `out/vmlinux.symvers`,
    `out/.config`, the KMI symbol lists, STG, `utsrelease.h`, `Image` and
    `EXPECTED_RELEASE` (logs to `ci-out/logs/kmi-validation.log`); any
    validation error fails the job before packaging or upload.
  - `package_ak3` step (only when `mode == flashable`): packages
    `ci-out/artifacts/anykernel3/Aphelion-Kernel-<rel_tag>-<commit12>-MT6897.zip`
    where `<rel_tag>` is derived from `EXPECTED_RELEASE` (for example
    `6.1.195-aphelion-v1.9.0-nightly+` → `v1.9.0-nightly`), verifies its
    `.sha256` sidecar.
  - Stages `Image`, `.config` (as `kernel.config`) and `build-info.txt` in
    `ci-out/artifacts/kernel/` with a `SHA256SUMS` file.
  - Always writes the job summary and uploads logs; saves ccache and ThinLTO
    cache after success or failure once ccache prep succeeded.
  - Action references are pinned by commit SHA:
    `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1` (v7.0.1),
    `actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9` and
    `actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9` (v6.1.0),
    `actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9`
    (v7.0.2).
- **debug-config job** (`ubuntu-24.04`, `needs: lint`, 240 min timeout, runs in
  parallel with `build`): checks out the same source/toolchain, restores or
  downloads the pinned Neutron Clang toolchain (without saving a duplicate
  toolchain cache), and runs `scripts/build_debug_kernel.sh --clean` with
  `OUT=$GITHUB_WORKSPACE/out-debug`. This builds an arm64 `Image` from
  `aphelion_defconfig` merged with `arch/arm64/configs/aphelion_debug.config`
  (KASAN generic, UBSAN, lockdep, KUnit tests) and asserts the debug config
  invariants before compiling. It uploads `ci-out/logs/` as
  `aphelion-debug-logs` (`debug-dependencies.log`, `debug-toolchain.txt`,
  `debug-build.log`, `debug.config`).
- **release job** (`ubuntu-24.04`, `needs: [build, debug-config]`, triggered
  only by `push` of tags matching `v*`): runs with job-scoped
  `contents: write` and `actions: read`; downloads the `aphelion-anykernel3`
  and `aphelion-kernel` artifacts, verifies the ZIP `.sha256` and kernel
  `SHA256SUMS`, then creates or updates the GitHub Release for the tag using
  `gh release create`/`gh release upload --clobber`. Release assets are the
  AnyKernel3 ZIP and `.sha256`, raw `Image`, `SHA256SUMS`, `kernel.config` and
  `build-info.txt`. Otherwise the workflow remains read-only.

### Artifacts and checksums

Artifacts are retained for 14 days:

- `aphelion-build-logs` (always, `if-no-files-found: warn`): `configure.log`,
  `build.log`, `dependencies.log`, `kmi-validation.log`, `build-info.txt`,
  `ccache-stats.txt`, and `anykernel3-package.txt` when packaged.
- `aphelion-kernel` (on success; both modes): `Image`, `kernel.config`,
  `build-info.txt`, `SHA256SUMS` (verified at staging time).
- `aphelion-anykernel3` (on success and `mode == flashable`): the AnyKernel3 ZIP
  and its `.sha256` sidecar (no directory-level `SHA256SUMS`).
- `aphelion-debug-logs` (always from the `debug-config` job, `if-no-files-found: warn`):
  `debug-build.log`, `debug-dependencies.log`, `debug-toolchain.txt` and
  `debug.config`.

Additional pinned action used by the release job:
`actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333`
(v8.0.2).

CI does not produce a `boot.img`; the 64 MiB AVB-signed `boot.img` is produced
locally by `scripts/build_and_release.sh`. No DTB/DTBO artifact is produced: no
MT6897 board DTS exists in `arch/arm64/boot/dts`; the device uses stock
DTBO/vendor_boot. Private boot templates, private/production signing keys,
AI/research files, prompts and credentials are never packaged or published;
the committed AVB and module-signing test keys are public test material, not
secrets.

## 7. Kernel-only AnyKernel3 Recovery ZIP

`scripts/build_anykernel_zip.sh` packages a pinned AnyKernel3
(`41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1`, archive SHA-256
`792b37fec7d1221570a4f1deb777a2d2cb8261596b1465a70bd7abfb30e268a2`) using
`packaging/anykernel3/anykernel.sh`. The ZIP contains only the allowlisted
payload:

- `Image`
- `anykernel.sh`
- `META-INF/com/google/android/update-binary`
- `META-INF/com/google/android/updater-script`
- `tools/{ak3-core.sh,busybox,fec,httools_static,lptools_static,magiskboot,magiskpolicy,snapshotupdater_static}`
- `LICENSE`

The installer uses `BLOCK=boot`, `IS_SLOT_DEVICE=1`, `do.devicecheck=1`
(TB373FU/TB375FC and lowercase variants), `do.modules=0`,
`do.systemless=0`, `PATCH_VBMETA_FLAG=auto`, and executes only
`split_boot; flash_boot;`. It reads and repacks the existing on-device `boot`
partition, replacing its kernel while preserving the existing ramdisk/header
fields and AVB flags. It does not ship or touch `init_boot`, `vendor_boot`,
`dtbo`, `vbmeta`, `vendor_dlkm` or `system_dlkm`, and does not use
`write_boot`. The script verifies upstream AnyKernel3 file hashes, the Image
release/banner, allowlists every ZIP entry, writes a `.sha256` sidecar and
verifies it:

```bash
scripts/build_anykernel_zip.sh \
  --image out/arch/arm64/boot/Image \
  --output dist/aphelion-kernel.zip \
  --expected-release 6.1.195-aphelion-v1.9.0-nightly+ \
  --expected-vermagic "6.1.195-aphelion-v1.9.0-nightly+ SMP preempt mod_unload modversions aarch64" \
  --anykernel3-archive /path/to/AnyKernel3-41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1.tar.gz
```

If `--expected-vermagic` is omitted, the script falls back to
`android/kmi_baseline_v1.9.0-nightly.vermagic` and derives
`--expected-release` from its first field. CI passes both explicitly.

Compilation or packaging success is not boot, vendor-module-load or
performance validation. Always keep a verified stock `boot` backup and follow
`Documentation/flashing.md`; do not flash or reboot without explicit user
approval.