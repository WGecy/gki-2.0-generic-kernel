### AnyKernel3 Ramdisk Mod Script
### GKI 2.0 Generic Kernel packaging configuration

### AnyKernel setup
# global properties
properties() { '
kernel.string=GKI 2.0 Generic Kernel - android15-6.6 - LZ4KDS + SDDC
do.devicecheck=0
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
do.check_boot_version=0
device.name1=
device.name2=
device.name3=
device.name4=
device.name5=
supported.versions=15
supported.patchlevels=
supported.vendorpatchlevels=
keycheck.timeout=10
'; } # end properties


### AnyKernel install
## boot shell variables
block=boot
is_slot_device=auto
ramdisk_compression=auto
patch_vbmeta_flag=auto
no_magisk_check=1

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh

# The packaged image is built only for GKI 2.0 android15-6.6 with 4 KiB
# pages.  The backend also enforces supported.versions=15 against the
# installed /system/build.prop.  Refuse every other running kernel: the old
# wildcard template accepted 5.10/5.15/6.1/6.12 and even other 6.6 KMIs.
kernel_release="$(uname -r 2>/dev/null)"
android_release="$(getprop ro.build.version.release 2>/dev/null)"
case "$kernel_release" in
    6.6.*-android15-*4k*) target_kernel=true ;;
    *) target_kernel=false ;;
esac

ui_print " " "Target kernel: GKI 2.0 android15-6.6 (4 KiB pages)"
ui_print " " "Running kernel: ${kernel_release:-unknown}"
ui_print " " "Android release: ${android_release:-unknown}"
if [ "$target_kernel" != true ]; then
    abort " " "Unsupported kernel. This image requires an android15-6.6 4K kernel. Aborting..."
fi
ui_print " " "Target kernel check passed."

# boot install
split_boot

if [ -f "$SPLITIMG/ramdisk.cpio" ]; then
    unpack_ramdisk
    write_boot
else
    flash_boot
fi

ui_print " "
ui_print "GKI 2.0 Generic Kernel flash complete."
ui_print "Features: BakaSU (Built-In), fusebpf, SUSFS, ADIOS, Unicode bypass, LZ4KDS + SDDC zram."
ui_print "This private zram driver is experimental on generic GKI; retain a boot image backup."
ui_print " "
