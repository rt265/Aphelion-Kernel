# ZRAM 压缩算法与容量 KernelSU 模块（含 Material 3 WebUI）

内核 defconfig 默认 ZRAM 主压缩算法为 `lz4kd`（`CONFIG_ZRAM_DEF_COMP="lz4kd"`），
但厂商 `/vendor/etc/init/hw/init.mt6897.rc`（及 `init.mt8792.rc`）第 204 行会在启动时写入：

```
write /sys/block/zram0/comp_algorithm lz4
```

而主压缩算法和 `disksize` 在 zram 初始化完成后都无法再修改（`-EBUSY`）。

本模块提供：

- **自由选择主压缩算法**：支持内核中注册的全部算法（常为
  `lzo` / `lzo-rle` / `lz4` / `lz4hc` / `lz4kd` / `lz4kdr` / `zstd`），
  选择保存在 `config.conf`（`PRIMARY=...`，默认 `lz4kd`）。
- **调整 ZRAM 容量**：`config.conf` 中的 `SIZE_MB` 可设为自定义容量（MiB，上限 32768），
  或 `0` 跟随厂商 init 设置的默认容量。模块在首次修改前会把 vendor 默认容量记录到
  `vendor_size`（每次开机由 `service.sh` 刷新），因此从自定义切回“跟随系统”也能恢复原大小。
- **开机自动应用**：`service.sh` 异步等待厂商把 zram0 配置为 swap 完成后调用 `apply.sh`。
- **即时切换**：无需重启，`apply.sh` 会 `swapoff` → `reset` → 写入目标算法与容量 →
  恢复原 `recomp_algorithm` 多级重压缩链 → `mkswap` + `swapon`，并保留原 swap 优先级。
- **Material 3 WebUI**：在 KernelSU/BakaSU 管理器模块页面点开即可查看当前实际算法/容量、
  swap 使用量、已配置项、多级重压缩信息，可选择算法、选择“跟随系统”或自定义容量
  （滑块 512 MB–16 GB + 2/4/6/8/12/16 GB 预设），点“应用”立即生效。
  WebUI 使用管理器的 `internal/colors.css` 动态取色（Monet），跟随系统深浅色与主题色。

任何一步失败都会尝试恢复原算法、原容量与 swap，不会让设备失去 swap。所有操作记录在模块目录下的
`zram-manager.log`。

## 文件

| 文件 | 作用 |
| --- | --- |
| `module.prop` | 模块信息 |
| `config.conf` | 保存主压缩算法（`PRIMARY`）与容量（`SIZE_MB`，0=跟随系统） |
| `service.sh` | 开机等待 zram0 就绪后应用配置 |
| `apply.sh` | 执行算法/容量切换并持久化选择，可供 WebUI 调用 |
| `state.sh` | 输出 WebUI 所需状态（KEY=VALUE） |
| `webroot/` | Material 3 WebUI（`index.html` / `style.css` / `app.js`） |

## 安装

KernelSU / BakaSU 管理器 → 模块 → 安装 `zram-manager-v2.2.zip` → 重启。

或 adb：

```bash
adb push zram-manager-v2.2.zip /data/local/tmp/
adb shell su -c "ksud module install /data/local/tmp/zram-manager-v2.2.zip"
adb reboot
```

## 使用 WebUI

重启后在管理器的模块页面打开本模块的 WebUI：

1. 顶部卡片显示当前实际生效的主压缩算法、ZRAM 容量、Swap 已用和已配置算法；
2. “ZRAM 容量”卡片可选择“跟随系统”或“自定义”，拖动滑块或点选预设容量；
3. 在“选择压缩算法”列表中点选算法；
4. 底部按钮会变为“应用并立即切换”，确认后模块会短暂关闭 swap 并重建 zram0，
   完成结果与日志显示在“操作结果”中；
5. 所有设置同时写入 `config.conf`，以后开机自动生效。

## 验证

```bash
cat /sys/block/zram0/comp_algorithm
# 方括号内为当前生效算法，例如 lzo lzo-rle lz4 lz4hc [lz4kd] lz4kdr zstd
cat /sys/block/zram0/disksize

cat /data/adb/modules/zram-manager/config.conf
cat /data/adb/modules/zram-manager/vendor_size
cat /data/adb/modules/zram-manager/zram-manager.log
cat /proc/swaps
```

命令行手动切换也可以直接调用 `apply.sh <算法> <容量MB>`（容量 0 = 跟随系统）：

```bash
su -c "ASH_STANDALONE=1 /data/adb/ksu/bin/busybox sh /data/adb/modules/zram-manager/apply.sh zstd 8192"
```

## 卸载

管理器停用/卸载模块后重启即可恢复厂商默认的算法与容量。
