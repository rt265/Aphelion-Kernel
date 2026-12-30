#!/data/adb/ksu/bin/busybox sh
# Wait for vendor/userspace to finish configuring zram0 as swap, remember
# the vendor disksize, then apply the compressor/size from config.conf.

MODDIR=${0%/*}
SYS=/sys/block/zram0
LOG="$MODDIR/zram-manager.log"
VENDOR_SIZE_FILE="$MODDIR/vendor_size"

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}

find_busybox() {
    bb=$(command -v busybox 2>/dev/null)
    if [ -n "$bb" ] && [ -x "$bb" ]; then
        echo "$bb"
        return
    fi
    for p in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /system/bin/busybox; do
        if [ -x "$p" ]; then
            echo "$p"
            return
        fi
    done
    echo ""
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

# Fresh vendor size for this boot (used when SIZE_MB=0 follows system).
case "$disksize" in
    ''|*[!0-9]*) ;;
    *)
        printf '%s\n' "$disksize" > "$VENDOR_SIZE_FILE" 2>/dev/null
        chmod 644 "$VENDOR_SIZE_FILE" 2>/dev/null
        ;;
esac

target=lz4kd
size_mb=0
if [ -f "$MODDIR/config.conf" ]; then
    . "$MODDIR/config.conf"
    [ -n "${PRIMARY:-}" ] && target="$PRIMARY"
    case "${SIZE_MB:-0}" in
        ''|*[!0-9]*) size_mb=0 ;;
        *) size_mb="$SIZE_MB" ;;
    esac
fi

log "service.sh: 应用配置 算法='$target' 容量=${size_mb}MB（0=跟随系统）"

# Invoke apply.sh explicitly through busybox sh: module installs do not
# guarantee the executable bit or a working shebang path, and a direct
# exec failure would otherwise be silent.
BB=$(find_busybox)
if [ -n "$BB" ]; then
    ASH_STANDALONE=1 "$BB" sh "$MODDIR/apply.sh" "$target" "$size_mb" >/dev/null 2>>"$LOG"
    rc=$?
else
    ASH_STANDALONE=1 sh "$MODDIR/apply.sh" "$target" "$size_mb" >/dev/null 2>>"$LOG"
    rc=$?
fi
log "service.sh: apply.sh 退出码=$rc"
exit 0
