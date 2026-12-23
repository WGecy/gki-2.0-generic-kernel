#!/system/bin/sh
# KernelSU / Magisk installer hook. Nothing is mounted or replaced; only scripts are installed.
ui_print "*******************************"
ui_print " LZ4KD Built-in Zram Switch"
ui_print "*******************************"
ui_print "- Uses the lz4kd already built into the kernel Image"
ui_print "- Keeps the vendor zram.ko and switches zram0 after boot"
ui_print "- Log: /data/adb/lz4kd/service.log"
ui_print "- Safe mode: create /data/adb/lz4kd/disable and reboot"
exit 0
