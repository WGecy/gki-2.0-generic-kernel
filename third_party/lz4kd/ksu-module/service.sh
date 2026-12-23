#!/system/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# LZ4KD Built-in Zram Switch (KernelSU / Magisk late_start service)
#
# The kernel Image already registers lz4kd with the Crypto API.  We do NOT
# replace or rebuild zram: the vendor zram.ko stays loaded, and once Android
# has finished booting we move zram0 from its vendor default (usually lzo-rle)
# to lz4kd with the normal zram sysfs interface, preserving the disksize.
#
# Overridable only for local testing; Android uses the defaults below.

MODDIR=${0%/*}
DATA_DIR="${LZ4KD_DATA:-/data/adb/lz4kd}"
LOG_FILE="$DATA_DIR/service.log"
DISABLE_FILE="$DATA_DIR/disable"
NO_AUTO_FILE="$DATA_DIR/no_auto_zram"
ZRAM_SYS="${LZ4KD_ZRAM_SYS:-/sys/block/zram0}"
ZRAM_DEV="${LZ4KD_ZRAM_DEV:-/dev/block/zram0}"
PROC_CRYPTO="${LZ4KD_PROC_CRYPTO:-/proc/crypto}"
ALGO="${LZ4KD_ALGO:-lz4kd}"
BOOT_WAIT="${LZ4KD_BOOT_WAIT:-30}"

mkdir -p "$DATA_DIR" 2>/dev/null

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)] $*" >> "$LOG_FILE" 2>/dev/null
}

# Keep the log bounded across many boots (truncate to its last 32 KiB).
if [ -f "$LOG_FILE" ]; then
    size=$(wc -c < "$LOG_FILE" 2>/dev/null | tr -d ' ')
    if [ -n "$size" ] && [ "$size" -gt 65536 ] 2>/dev/null; then
        tail -c 32768 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv "$LOG_FILE.tmp" "$LOG_FILE"
    fi
fi

# Safe mode: user can create this file from recovery/root explorer to disable.
if [ -f "$DISABLE_FILE" ]; then
    exit 0
fi

# Wait (bounded) until Android reports boot completed, so switching zram does not
# compete with boot-time memory pressure. If it never appears we still proceed
# after the timeout; failure to switch must never block the boot itself.
waited=0
while [ "$(getprop sys.boot_completed 2>/dev/null | tr -d '\r\n ')" != "1" ]; do
    [ "$waited" -ge "$BOOT_WAIT" ] && break
    sleep 1
    waited=$((waited + 1))
done

if [ -f "$NO_AUTO_FILE" ]; then
    log "no_auto_zram present, leaving zram0 untouched"
    exit 0
fi

if [ ! -e "$ZRAM_DEV" ] || [ ! -f "$ZRAM_SYS/comp_algorithm" ]; then
    log "zram0 not present yet (dev=$ZRAM_DEV sys=$ZRAM_SYS), nothing to do"
    exit 0
fi

# The algorithm comes from the kernel Image, not from a loadable module.
if ! grep -qw "$ALGO" "$PROC_CRYPTO" 2>/dev/null; then
    log "built-in $ALGO is not registered in $PROC_CRYPTO; flash the LZ4KD-enabled Image. Skipping."
    exit 0
fi

CURRENT_ALG=$(grep -o '\[[^]]*\]' "$ZRAM_SYS/comp_algorithm" 2>/dev/null | tr -d '[]' | head -n 1)
log "kernel=$(uname -r) current=$CURRENT_ALG target=$ALGO"
if [ "$CURRENT_ALG" = "$ALGO" ]; then
    log "zram0 already uses $ALGO, nothing to do"
    exit 0
fi

DISKSIZE=$(cat "$ZRAM_SYS/disksize" 2>/dev/null | tr -d '\r\n ')
if [ -z "$DISKSIZE" ] || [ "$DISKSIZE" = "0" ]; then
    if echo "$ALGO" > "$ZRAM_SYS/comp_algorithm" 2>>"$LOG_FILE"; then
        log "zram0 is uninitialized; selected $ALGO before disksize is set"
    else
        log "failed to select $ALGO on uninitialized zram0"
    fi
    exit 0
fi

# Already initialized as swap. Mirror upstream lz4kd-lkm service.sh:
# bring all swapped pages back with swapoff, reset zram0, choose lz4kd, then
# recreate the swap device with the original disksize.
if ! swapoff "$ZRAM_DEV" >> "$LOG_FILE" 2>&1; then
    log "swapoff $ZRAM_DEV failed; keep original $CURRENT_ALG (no reset attempted)"
    exit 0
fi

if ! echo 1 > "$ZRAM_SYS/reset" 2>>"$LOG_FILE"; then
    log "zram0 reset failed; attempting to restore original $CURRENT_ALG"
    echo "$CURRENT_ALG" > "$ZRAM_SYS/comp_algorithm" 2>>"$LOG_FILE"
    echo "$DISKSIZE" > "$ZRAM_SYS/disksize" 2>>"$LOG_FILE"
    mkswap "$ZRAM_DEV" >> "$LOG_FILE" 2>&1 && swapon "$ZRAM_DEV" >> "$LOG_FILE" 2>&1
    exit 0
fi

if echo "$ALGO" > "$ZRAM_SYS/comp_algorithm" 2>>"$LOG_FILE"; then
    echo "$DISKSIZE" > "$ZRAM_SYS/disksize" 2>>"$LOG_FILE"
    if mkswap "$ZRAM_DEV" >> "$LOG_FILE" 2>&1 && swapon "$ZRAM_DEV" >> "$LOG_FILE" 2>&1; then
        log "OK: zram0 switched $CURRENT_ALG -> $ALGO (disksize=$DISKSIZE), swap re-enabled"
        exit 0
    fi
    log "ERROR: mkswap/swapon failed after selecting $ALGO; restoring original $CURRENT_ALG"
else
    log "selecting $ALGO was rejected; restoring original $CURRENT_ALG"
fi

# Selection or swap re-enable failed: put the previous backend back in service.
echo "$CURRENT_ALG" > "$ZRAM_SYS/comp_algorithm" 2>>"$LOG_FILE"
echo "$DISKSIZE" > "$ZRAM_SYS/disksize" 2>>"$LOG_FILE"
if mkswap "$ZRAM_DEV" >> "$LOG_FILE" 2>&1 && swapon "$ZRAM_DEV" >> "$LOG_FILE" 2>&1; then
    log "restored original $CURRENT_ALG"
else
    log "ERROR: could not re-enable zram swap; run 'swapon -a' or reboot to recover"
fi
exit 0
