# ZRAM LZ4KD KernelSU 模块

内核 defconfig 默认 ZRAM 主压缩算法为 `lz4kd`（`CONFIG_ZRAM_DEF_COMP="lz4kd"`），
但厂商 `/vendor/etc/init/hw/init.mt6897.rc`（及 `init.mt8792.rc`）第 204 行会在启动时写入：

```
write /sys/block/zram0/comp_algorithm lz4
```

而主压缩算法在 zram 初始化完成后无法再修改（`-EBUSY`）。

本模块通过 KernelSU 的 `service.sh`（异步执行，不阻塞启动）等待厂商把 zram0
配置为 swap 完成后：

1. `swapoff /dev/block/zram0`
2. `echo 1 > /sys/block/zram0/reset`（reset 会把主压缩器恢复为内核默认 `lz4kd`，次级压缩器恢复为 `zstd`）
3. 校验并写入 `lz4kd`
4. 用原 `disksize` 重新初始化 zram0
5. 恢复原 `recomp_algorithm` 多级重压缩配置
6. `mkswap` + `swapon`（尽量保持原优先级）

任何一步失败都会尝试恢复 swap，不会让设备失去 swap。若当前已是 `[lz4kd]` 则直接退出。
所有操作记录在模块目录下的 `zram_lz4kd.log`。

## 安装

KernelSU / BakaSU 管理器 → 模块 → 安装 `zram_lz4kd-v1.0.zip` → 重启。

或 adb：

```bash
adb push zram_lz4kd-v1.0.zip /data/local/tmp/
adb shell su -c "ksud module install /data/local/tmp/zram_lz4kd-v1.0.zip"
adb reboot
```

## 验证

```bash
cat /sys/block/zram0/comp_algorithm
# 应显示 lzo lzo-rle lz4 lz4hc [lz4kd] lz4kdr zstd

cat /data/adb/modules/zram_lz4kd/zram_lz4kd.log
cat /proc/swaps
```

## 卸载

管理器停用/卸载模块后重启即可恢复厂商默认 `lz4`。
