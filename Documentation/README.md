# Aphelion Kernel Documentation

This directory contains technical documentation, feature specifications, build instructions, and release notes for **Aphelion Kernel** on the **Lenovo Idea Tab Pro / XiaoXin Pad Pro 12.7 2025 (TB373FU / TB375FC / MT6897 / Dimensity 8300)**.

## Index

1. [Features & Capabilities](features.md) - Complete technical breakdown of custom features, root integration, security enhancements, and subsystem patches.
2. [Compilation & Build Guide](build.md) - Instructions for compiling the kernel cleanly using Neutron Clang, Kbuild incremental optimization, and ccache.
3. [Flashing & Verification](flashing.md) - Step-by-step procedures for flashing the AnyKernel3 ZIP or `boot.img`, slot verification, and recovery safeguards.
4. [Releases & Changelogs](releases/) - Shipped version notes and signing artifacts.

## System Architecture

- **Target Device:** Lenovo Idea Tab Pro / XiaoXin Pad Pro 12.7 2025 (TB373FU / TB375FC)
- **SoC:** MediaTek MT6897 (Dimensity 8300)
- **Base Kernel:** Google Android Common Kernel (ACK) `android14-6.1-lts` (Linux 6.1.196) 
- **Architecture:** ARM64 (`aarch64`)
- **KMI Compliance:** Strict adherence to Android 14 GKI Kernel Module Interface (KMI). Core exported structs in `include/linux/` remain unmodified; custom state overlays use approved `ANDROID_KABI_RESERVE` fields to guarantee full compatibility with stock OEM/vendor prebuilt modules (`.ko`).
- **Toolchain:** [Neutron Clang](https://github.com/Neutron-Toolchains/clang-build-catalogue) `06092026` (LLVM 24.0.0git) with `LLVM=1`, ThinLTO + ccache, `-march=armv9-a -mtune=cortex-a715`.
