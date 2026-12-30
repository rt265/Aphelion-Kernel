#!/data/adb/ksu/bin/busybox sh
# Emit current zram0 / configuration state as KEY=VALUE lines for the WebUI.

MODDIR=${0%/*}
SYS=/sys/block/zram0
CONF="$MODDIR/config.conf"
VENDOR_SIZE_FILE="$MODDIR/vendor_size"

configured=lz4kd
size_mb=0
if [ -f "$CONF" ]; then
    . "$CONF" 2>/dev/null
    [ -n "${PRIMARY:-}" ] && configured="$PRIMARY"
    case "${SIZE_MB:-0}" in
        ''|*[!0-9]*) size_mb=0 ;;
        *) size_mb="$SIZE_MB" ;;
    esac
fi

echo "MODDIR=$MODDIR"
echo "CONFIGURED=$configured"
echo "CONFIGURED_SIZE_MB=$size_mb"

vendor_size=$(cat "$VENDOR_SIZE_FILE" 2>/dev/null)
case "$vendor_size" in
    ''|*[!0-9]*) vendor_size="" ;;
esac
echo "VENDOR_SIZE_BYTES=$vendor_size"

if [ ! -e "$SYS/comp_algorithm" ]; then
    echo "ZRAM_EXISTS=0"
    exit 0
fi

echo "ZRAM_EXISTS=1"

raw=$(cat "$SYS/comp_algorithm" 2>/dev/null)
echo "CURRENT_RAW=$raw"

current=$(printf '%s\n' "$raw" | tr ' ' '\n' | sed -n 's/^\[\(.*\)\]$/\1/p' | head -n 1)
echo "CURRENT=$current"

available=$(printf '%s\n' "$raw" | tr ' ' '\n' | tr -d '[]' | tr '\n' ' ')
echo "AVAILABLE=$available"

echo "DISKSIZE=$(cat "$SYS/disksize" 2>/dev/null)"

recomp=$(cat "$SYS/recomp_algorithm" 2>/dev/null | tr '\n' ' ')
echo "RECOMP=$recomp"

echo "RECOMP_IMMEDIATE=$(cat /proc/sys/vm/zram_recomp_immediate 2>/dev/null)"

awk '$1 ~ /zram0$/ {
    printf "SWAP_DEVICE=%s\nSWAP_TYPE=%s\nSWAP_SIZE_KB=%s\nSWAP_USED_KB=%s\nSWAP_PRIORITY=%s\n", $1, $2, $3, $4, $5
    found=1
    exit
}
END {
    if (!found) printf "SWAP_DEVICE=\nSWAP_TYPE=\nSWAP_SIZE_KB=0\nSWAP_USED_KB=0\nSWAP_PRIORITY=\n"
}' /proc/swaps 2>/dev/null

exit 0
