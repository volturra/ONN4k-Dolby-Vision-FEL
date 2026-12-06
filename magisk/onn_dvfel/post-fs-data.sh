#!/system/bin/sh
# Early boot hook: patches and bind-mounts opt-in video libraries (DV_P7 / VC1_HW)
# before android.hardware.media.c2@1.2-service and mediaserver start.
MODDIR=$(CDPATH= cd -- "${0%/*}" && pwd)
. "$MODDIR/common/compat.sh"

LOG="$DATA/log.txt"
ensure_data_dir
[ -f "$DATA/settings.conf" ] || cp "$MODDIR/settings.conf" "$DATA/settings.conf" 2>/dev/null || true
read_settings_conf "$DATA/settings.conf"

# Fast exit for stock defaults when neither video patch is opted in.
if [ "$DV_P7" != "1" ] && [ "$VC1_HW" != "1" ]; then
  exit 0
fi

log() { printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

if is_locked_out; then
  log "post-fs-data: module locked out; skipping opt-in video bind-mounts"
  exit 0
fi

DEV=$(getprop ro.product.device)
REL=$(uname -r)
FW=$(getprop ro.build.version.incremental)
if ! validate_platform_compat "$DEV" "$REL" "$FW"; then
  log "post-fs-data: incompatible platform ($COMPAT_REASON); skipping video bind-mounts"
  exit 0
fi

sh "$MODDIR/dvfelctl" apply-video --boot >> "$LOG" 2>&1 || log "warn: post-fs-data apply-video failed"
