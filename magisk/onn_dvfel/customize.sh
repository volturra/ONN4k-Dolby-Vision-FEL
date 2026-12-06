# Installer checks for the onn 4K Pro Dolby Vision FEL module (Magisk / KernelSU / APatch).
_ONN_INSTALLER_MODE=1
. "$MODPATH/common/compat.sh"

DEV=$(getprop ro.product.device)
REL=$(uname -r)
FW=$(getprop ro.build.version.incremental)
validate_platform_compat "$DEV" "$REL" "$FW" || abort "! Unsupported platform: $COMPAT_REASON"
KO_PATH=$(resolve_dvfel_ko "$MODPATH" "$REL") || abort "! Missing dvfel.ko for kernel $REL"

ui_print "- Device $DEV, firmware $FW, kernel $REL"
ui_print "- Root manager: $(detect_manager)"
panic_guard_reset "$MODPATH"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/dvfelctl" 0 0 0755
set_perm "$MODPATH/lldv_setup.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
ui_print "- Kernel module: ${KO_PATH#$MODPATH/}"
ui_print "- Settings: open the Dolby Vision FEL app (no root grant needed)"
