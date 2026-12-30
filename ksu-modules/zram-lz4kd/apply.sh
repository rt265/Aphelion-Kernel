#!/data/adb/ksu/bin/busybox sh
# Apply a ZRAM primary compressor to zram0 and persist it in config.conf.
#
# Usage: apply.sh [algorithm]
#   (no argument = use PRIMARY from config.conf, default lz4kd)
#
# Vendor init writes "lz4" before zram is initialized; the primary
# compressor can only be changed while zram is uninitialized. So we
# swapoff, reset zram0 (defaulting back to the kernel's lz4kd), choose the
# requested algorithm, rebuild the device with the original disksize and
# restore the swap priority plus any secondary recompression chain.

MODDIR=${0%/*}
SYS=/sys/block/zram0
DEV=/dev/block/zram0
CONF="$MODDIR/config.conf"
LOG="$MODDIR/zram_lz4kd.log"

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
    echo "$*"
}

if [ ! -e "$SYS/comp_algorithm" ]; then
    log "错误：未找到 $SYS/comp_algorithm"
    exit 1
fi

target="$1"
if [ -z "$target" ]; then
    [ -f "$CONF" ] && . "$CONF"
    target=${PRIMARY:-lz4kd}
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

# Persist the choice first so the next boot uses it even if a live switch
# below is refused (e.g. swapoff fails).
printf 'PRIMARY=%s\n' "$target" > "$CONF.tmp" && mv -f "$CONF.tmp" "$CONF"
chmod 644 "$CONF" 2>/dev/null

cur_alg=$(printf '%s\n' "$cur_raw" | tr ' ' '\n' | sed -n 's/^\[\(.*\)\]$/\1/p' | head -n 1)
case "$cur_raw" in
    *"[$target]"*)
        log "主压缩算法已是 [$target]，无需更改"
        exit 0
        ;;
esac

disksize=$(cat "$SYS/disksize" 2>/dev/null)
if [ -z "$disksize" ] || [ "$disksize" = "0" ]; then
    log "错误：zram0 尚未初始化（disksize=0）"
    exit 3
fi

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

log "切换主压缩算法：${cur_alg:-?} -> $target（disksize=$disksize，swap已用=${used_kb}KB）"

do_mkswap() {
    if [ -x /system/bin/mkswap ]; then
        /system/bin/mkswap "$swapdev" >>"$LOG" 2>&1
    elif command -v mkswap >/dev/null 2>&1; then
        mkswap "$swapdev" >>"$LOG" 2>&1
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
    log "尝试恢复 swap，当前算法=$(cat "$SYS/comp_algorithm" 2>/dev/null)"
    if [ "$(cat "$SYS/disksize" 2>/dev/null)" = "0" ] || [ -z "$(cat "$SYS/disksize" 2>/dev/null)" ]; then
        echo "$disksize" > "$SYS/disksize" 2>>"$LOG"
    fi
    restore_recomp
    if [ "$was_swapped" = "1" ]; then
        do_mkswap
        do_swapon
    fi
    log "恢复完成，当前算法=$(cat "$SYS/comp_algorithm" 2>/dev/null)"
}

if [ "$was_swapped" = "1" ]; then
    if ! swapoff "$swapdev" >>"$LOG" 2>&1; then
        log "错误：swapoff 失败，放弃切换（仍使用 [${cur_alg:-?}]）"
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

if ! echo "$disksize" > "$SYS/disksize" 2>>"$LOG"; then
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

log "完成：主压缩算法已切换为 [$target]，disksize=$(cat "$SYS/disksize" 2>/dev/null)，recomp=$(cat "$SYS/recomp_algorithm" 2>/dev/null | tr '\n' ' ')"
exit 0
