#!/system/bin/sh
# KernelSU module: make zram0 actually use the kernel-default LZ4KD.
#
# Vendor init (init.mt6897.rc / init.mt8792.rc) writes "lz4" to
# /sys/block/zram0/comp_algorithm before zram is initialized. The primary
# compressor can only be changed while the device is uninitialized, so
# once userspace has finished configuring zram and enabling swap we
# swapoff, reset zram0 (reset restores the kernel default lz4kd), rebuild
# the device with the original disksize, and restore the swap priority and
# any secondary recompression algorithms.

MODDIR=${0%/*}
SYS=/sys/block/zram0
DEV=/dev/block/zram0
TARGET=lz4kd
LOG="$MODDIR/zram_lz4kd.log"
EMPTY=0

log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"
}

: > "$LOG" 2>/dev/null
log "service.sh start"

if [ ! -e "$SYS/comp_algorithm" ]; then
    log "$SYS not found, abort"
    exit 0
fi

# Wait until vendor/userspace has finished setting up zram0 and swapon'd it.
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
    log "timeout waiting for zram0 to become active swap, skip"
    exit 0
fi

cur=$(cat "$SYS/comp_algorithm" 2>/dev/null)
case "$cur" in
    *"[$TARGET]"*)
        log "primary compressor already [$TARGET], nothing to do"
        exit 0
        ;;
esac

if ! echo "$cur" | tr ' ' '\n' | grep -qx "$TARGET"; then
    log "$TARGET not available in: $cur"
    exit 0
fi

recomp_old=$(cat "$SYS/recomp_algorithm" 2>/dev/null)
swapdev=$(awk '$1 ~ /zram0$/ {print $1; exit}' /proc/swaps 2>/dev/null)
used_kb=$(awk '$1 ~ /zram0$/ {print $4; exit}' /proc/swaps 2>/dev/null)
prio=$(awk '$1 ~ /zram0$/ {print $5; exit}' /proc/swaps 2>/dev/null)
[ -n "$swapdev" ] || swapdev="$DEV"
[ -n "$used_kb" ] || used_kb=0
log "before: alg='$cur' disksize=$disksize used=${used_kb}KB prio=${prio:-?} recomp='$recomp_old'"

do_mkswap() {
    if [ -x /system/bin/mkswap ]; then
        /system/bin/mkswap "$swapdev" >>"$LOG" 2>&1
    elif command -v mkswap >/dev/null 2>&1; then
        mkswap "$swapdev" >>"$LOG" 2>&1
    else
        log "mkswap not found"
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
            log "restored recomp prio $p = $alg"
        else
            log "failed to restore recomp prio $p = $alg"
        fi
    done
}

restore_after_failure() {
    log "attempting recovery, current alg=$(cat "$SYS/comp_algorithm" 2>/dev/null)"
    if [ "$(cat "$SYS/disksize" 2>/dev/null)" = "0" ] || [ -z "$(cat "$SYS/disksize" 2>/dev/null)" ]; then
        echo "$disksize" > "$SYS/disksize" 2>>"$LOG"
    fi
    restore_recomp
    do_mkswap
    do_swapon
    grep "zram0" /proc/swaps >> "$LOG" 2>/dev/null
    log "recovery done, alg=$(cat "$SYS/comp_algorithm" 2>/dev/null)"
}

if ! swapoff "$swapdev" >>"$LOG" 2>&1; then
    log "swapoff failed, abort (zram left as '$cur')"
    exit 0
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
    log "reset failed (device busy?), abort"
    restore_after_failure
    exit 0
fi

if ! echo "$TARGET" > "$SYS/comp_algorithm" 2>>"$LOG"; then
    log "write comp_algorithm failed"
    restore_after_failure
    exit 0
fi

cur2=$(cat "$SYS/comp_algorithm" 2>/dev/null)
case "$cur2" in
    *"[$TARGET]"*) ;;
    *)
        log "verify primary compressor failed: '$cur2'"
        restore_after_failure
        exit 0
        ;;
esac

if ! echo "$disksize" > "$SYS/disksize" 2>>"$LOG"; then
    log "write disksize failed"
    restore_after_failure
    exit 0
fi

restore_recomp

if ! do_mkswap; then
    log "mkswap failed"
    do_swapon
    exit 0
fi

if ! do_swapon; then
    log "swapon failed"
    exit 0
fi

grep "zram0" /proc/swaps >> "$LOG" 2>/dev/null
log "done: alg='$(cat "$SYS/comp_algorithm" 2>/dev/null)' disksize=$(cat "$SYS/disksize" 2>/dev/null) recomp='$(cat "$SYS/recomp_algorithm" 2>/dev/null)'"
exit 0
