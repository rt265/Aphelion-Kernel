#!/data/adb/ksu/bin/busybox sh
# Wait for vendor/userspace to finish configuring zram0 as swap, then apply
# the compressor chosen in config.conf (default lz4kd).

MODDIR=${0%/*}
SYS=/sys/block/zram0
LOG="$MODDIR/zram_lz4kd.log"

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}

: > "$LOG" 2>/dev/null
log "service.sh: 启动"

if [ ! -e "$SYS/comp_algorithm" ]; then
    log "service.sh: 未找到 $SYS，跳过"
    exit 0
fi

# Wait until vendor finished setting up zram0 and swapon'd it.
i=0
while [ "$i" -lt 120 ]; do
    disksize=$(cat "$SYS/disksize" 2>/dev/null)
    if [ -n "$disksize" ] && [ "$disksize" != "0" ] && grep -q "zram0" /proc/swaps 2>/dev/null; then
        break
    fi
    i=$((i + 1))
    sleep 1
done

if [ "$i" -ge 120 ]; then
    log "service.sh: 等待 zram0 成为 swap 超时，跳过"
    exit 0
fi

target=lz4kd
if [ -f "$MODDIR/config.conf" ]; then
    . "$MODDIR/config.conf"
    [ -n "${PRIMARY:-}" ] && target="$PRIMARY"
fi

log "service.sh: 应用配置算法 '$target'"
"$MODDIR/apply.sh" "$target" >/dev/null 2>&1
exit 0
