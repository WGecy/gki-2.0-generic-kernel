#!/system/bin/sh
# Optional KernelSU/Magisk module action: run the switch again now (idempotent).
MODDIR=${0%/*}
exec sh "$MODDIR/service.sh"
