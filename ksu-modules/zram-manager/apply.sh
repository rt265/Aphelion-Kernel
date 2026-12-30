#!/data/adb/ksu/bin/busybox sh
# Apply the configured ZRAM settings (primary compressor + size) to zram0.
#
# Usage: apply.sh [algorithm] [size_mb]
#   algorithm: one of the algorithms listed in comp_algorithm
#   size_mb:   0 = follow vendor/system default, otherwise size in MiB
#   (missing arguments are read from config.conf, defaults lz4kd / 0)
#
# Vendor init writes "lz4" and its own disksize before zram is initialized;
# the primary compressor and disksize can only be changed while zram is
# uninitialized. So we swapoff, reset zram0 (defaults back to kernel lz4kd),
# apply the chosen algorithm and size, restore the swap priority and any
# secondary recompression chain, then mkswap + swapon.

MODDIR=${0%/*}
SYS=/sys/block/zram0
DEV=/dev/block/zram0
CONF="$MODDIR/config.conf"
VENDOR_SIZE_FILE="$MODDIR/vendor_size"
LOG="$MODDIR/zram-manager.log"
MAX_SIZE_MB=32768

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
    echo "$*"
}

fmt_bytes() {
    b="$1"
    if [ "$b" -ge 1073741824 ] 2>/dev/null; then
        gb=$((b / 1073741824))
        frac=$(( (b % 1073741824) * 10 / 1073741824 ))
        echo "${gb}.${frac} GB"
    elif [ "$b" -ge 1048576 ] 2>/dev/null; then
        echo "$((b / 1048576)) MB"
    else
        echo "${b} B"
    fi
}

if [ ! -e "$SYS/comp_algorithm" ]; then
    log "错误：未找到 $SYS/comp_algorithm"
    exit 1
fi

target="$1"
if [ "$#" -ge 2 ]; then
    size_arg="$2"
else
    size_arg=""
fi

if [ -f "$CONF" ]; then
    . "$CONF"
fi

[ -n "$target" ] || target=${PRIMARY:-lz4kd}
if [ -n "$size_arg" ]; then
    size_mb="$size_arg"
else
    size_mb=${SIZE_MB:-0}
fi

cur_raw=$(cat "$SYS/comp_algorithm" 2>/dev/null)
available=$(printf '%s\n' "$cur_raw" | tr ' ' '\n' | tr -d '[]')

found=0
for a in $available; do
    if [ "$a" = "$target" ]; then
        found=1
        break
    fi
done
if [ "$found" != "1" ]; then
    log "错误：算法 '$target' 不可用（可用：$(echo $available)）"
    exit 2
fi

case "$size_mb" in
    ''|*[!0-9]*)
        log "错误：容量参数 '$size_mb' 不是有效的 MB 数值"
        exit 11
        ;;
esac
if [ "$size_mb" -gt "$MAX_SIZE_MB" ]; then
    log "错误：容量 ${size_mb}MB 超过上限 ${MAX_SIZE_MB}MB"
    exit 11
fi

# Persist the choice first so the next boot uses it even if a live switch
# below is refused (e.g. swapoff fails).
printf 'PRIMARY=%s\nSIZE_MB=%s\n' "$target" "$size_mb" > "$CONF.tmp" && mv -f "$CONF.tmp" "$CONF"
chmod 644 "$CONF" 2>/dev/null

cur_alg=$(printf '%s\n' "$cur_raw" | tr ' ' '\n' | sed -n 's/^\[\(.*\)\]$/\1/p' | head -n 1)

disksize=$(cat "$SYS/disksize" 2>/dev/null)
if [ -z "$disksize" ] || [ "$disksize" = "0" ]; then
    log "错误：zram0 尚未初始化（disksize=0）"
    exit 3
fi

# Remember the size the vendor init configured this boot, before we ever
# reset zram0. service.sh refreshes this file on every boot.
vendor_size=$(cat "$VENDOR_SIZE_FILE" 2>/dev/null)
case "$vendor_size" in
    ''|*[!0-9]*)
        vendor_size=""
        ;;
esac
if [ -z "$vendor_size" ] || [ "$vendor_size" = "0" ]; then
    vendor_size="$disksize"
    printf '%s\n' "$vendor_size" > "$VENDOR_SIZE_FILE" 2>/dev/null
    chmod 644 "$VENDOR_SIZE_FILE" 2>/dev/null
fi

if [ "$size_mb" -gt 0 ]; then
    desired_disksize=$((size_mb * 1048576))
else
    desired_disksize="$vendor_size"
fi

case "$cur_raw" in
    *"[$target]"*)
        if [ "$disksize" = "$desired_disksize" ]; then
            log "主压缩算法已是 [$target]、容量已是 $(fmt_bytes "$disksize")，无需更改"
            exit 0
        fi
        ;;
esac

recomp_old=$(cat "$SYS/recomp_algorithm" 2>/dev/null)
swap_entry=$(awk '$1 ~ /zram0$/ {print $1; exit}' /proc/swaps 2>/dev/null)
used_kb=$(awk '$1 ~ /zram0$/ {print $4; exit}' /proc/swaps 2>/dev/null)
prio=$(awk '$1 ~ /zram0$/ {print $5; exit}' /proc/swaps 2>/dev/null)
[ -n "$used_kb" ] || used_kb=0
was_swapped=0
if [ -n "$swap_entry" ]; then
    was_swapped=1
    swapdev="$swap_entry"
else
    swapdev="$DEV"
fi

log "切换设置：算法 ${cur_alg:-?} -> $target，容量 $(fmt_bytes "$disksize") -> $(fmt_bytes "$desired_disksize")（swap已用=${used_kb}KB）"

do_mkswap() {
    if [ -x /system/bin/mkswap ]; then
        /system/bin/mkswap "$swapdev" >>"$LOG" 2>&1
        return $?
    elif command -v mkswap >/dev/null 2>&1; then
        mkswap "$swapdev" >>"$LOG" 2>&1
        return $?
    else
        log "错误：找不到 mkswap"
        return 1
    fi
}

do_swapon() {
    if [ -n "$prio" ] && [ "$prio" -ge 0 ] 2>/dev/null; then
        swapon -p "$prio" "$swapdev" >>"$LOG" 2>&1 && return 0
    fi
    swapon "$swapdev" >>"$LOG" 2>&1
}

restore_recomp() {
    [ -n "$recomp_old" ] || return 0
    echo "$recomp_old" | tr '#' '\n' | while IFS= read -r seg; do
        case "$seg" in
            [0-9]*:*) ;;
            *) continue ;;
        esac
        p=${seg%%:*}
        alg=$(printf '%s\n' "$seg" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
        case "$p" in ''|*[!0-9]*) continue ;; esac
        [ -n "$alg" ] || continue
        if echo "algo=$alg priority=$p" > "$SYS/recomp_algorithm" 2>>"$LOG"; then
            log "已恢复多级重压缩 #$p = $alg"
        else
            log "警告：恢复多级重压缩 #$p = $alg 失败"
        fi
    done
}

restore_after_failure() {
    log "尝试恢复原设置，当前算法=$(cat "$SYS/comp_algorithm" 2>/dev/null)"
    if [ -n "$cur_alg" ]; then
        echo "$cur_alg" > "$SYS/comp_algorithm" 2>/dev/null
    fi
    if [ "$(cat "$SYS/disksize" 2>/dev/null)" = "0" ] || [ -z "$(cat "$SYS/disksize" 2>/dev/null)" ]; then
        echo "$disksize" > "$SYS/disksize" 2>>"$LOG"
    fi
    restore_recomp
    if [ "$was_swapped" = "1" ]; then
        do_mkswap
        do_swapon
    fi
    log "恢复完成，当前算法=$(cat "$SYS/comp_algorithm" 2>/dev/null)，容量=$(fmt_bytes "$(cat "$SYS/disksize" 2>/dev/null)")"
}

if [ "$was_swapped" = "1" ]; then
    if ! swapoff "$swapdev" >>"$LOG" 2>&1; then
        log "错误：swapoff 失败，放弃切换（仍使用 [${cur_alg:-?}]，容量 $(fmt_bytes "$disksize")）"
        exit 4
    fi
fi

ok=0
n=0
while [ "$n" -lt 5 ]; do
    if echo 1 > "$SYS/reset" 2>>"$LOG"; then
        ok=1
        break
    fi
    n=$((n + 1))
    sleep 1
done
if [ "$ok" != "1" ]; then
    log "错误：reset zram0 失败（设备忙？）"
    restore_after_failure
    exit 5
fi

if ! echo "$target" > "$SYS/comp_algorithm" 2>>"$LOG"; then
    log "错误：写入 comp_algorithm 失败"
    restore_after_failure
    exit 6
fi

cur2=$(cat "$SYS/comp_algorithm" 2>/dev/null)
case "$cur2" in
    *"[$target]"*) ;;
    *)
        log "错误：校验主压缩算法失败：$cur2"
        restore_after_failure
        exit 7
        ;;
esac

if ! echo "$desired_disksize" > "$SYS/disksize" 2>>"$LOG"; then
    log "错误：写入 disksize 失败"
    restore_after_failure
    exit 8
fi

restore_recomp

if [ "$was_swapped" = "1" ]; then
    if ! do_mkswap; then
        log "错误：mkswap 失败"
        exit 9
    fi
    if ! do_swapon; then
        log "错误：swapon 失败，swap 当前未启用"
        exit 10
    fi
fi

log "完成：算法=[$target]，容量=$(fmt_bytes "$(cat "$SYS/disksize" 2>/dev/null)")，recomp=$(cat "$SYS/recomp_algorithm" 2>/dev/null | tr '\n' ' ')"
exit 0
