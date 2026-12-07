#!/system/bin/sh
# Loads dvfel after boot, applies the saved output settings, then watches the display
# so the settings survive sleep and wake. Everything stays in memory.
MODDIR=$(CDPATH= cd -- "${0%/*}" && pwd)
. "$MODDIR/common/compat.sh"

LOG="$DATA/log.txt"
ensure_data_dir
[ -f "$DATA/settings.conf" ] || cp "$MODDIR/settings.conf" "$DATA/settings.conf"
# 2026.12.04: match content (WHEN=content) is the default. Older versions always saved
# WHEN=always (there was no choice), so switch those once; a later choice is kept.
if [ ! -f "$DATA/when_migrated" ]; then
  sed -i 's/^WHEN=.*/WHEN=content/' "$DATA/settings.conf"
  grep -q '^WHEN=' "$DATA/settings.conf" || printf '%s\n' "WHEN=content" >> "$DATA/settings.conf"
  : > "$DATA/when_migrated"
fi
log() { printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 200000 ]; then
  mv -f "$LOG" "$LOG.old"
fi

_BOOT_POLL=$(cfg_val 2 "${ONN_BOOT_POLL_SLEEP:-}")
_BOOT_SETTLE=$(cfg_val 5 "${ONN_BOOT_SETTLE_SLEEP:-}")
while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep "$_BOOT_POLL"; done
[ "$_BOOT_SETTLE" = "0" ] || sleep "$_BOOT_SETTLE"

DEV=$(getprop ro.product.device)
REL=$(uname -r)
FW=$(getprop ro.build.version.incremental)
if ! validate_platform_compat "$DEV" "$REL" "$FW"; then
  log "incompatible platform ($COMPAT_REASON), not loading"
  exit 0
fi

KO_PATH=$(resolve_dvfel_ko "$MODDIR" "$REL" || true)
if [ -z "$KO_PATH" ]; then
  log "missing dvfel.ko for kernel $REL, not loading"
  exit 0
fi

if ! panic_guard_check "$KO_PATH" "$MODDIR" "$REL"; then
  log "panic lockout active ($(cat "$LOCKED_OUT_FILE" 2>/dev/null || true)); module disabled"
  exit 0
fi
LOAD_KO=${PANIC_RECOVERY_KO:-$KO_PATH}
[ -n "$PANIC_RECOVERY_KO" ] && log "prior boot panic detected; recovering with fallback $LOAD_KO"

DEBUG_ROOT=$(cfg_val /sys/kernel/debug "${DEBUG_ROOT:-}")
mountpoint -q "$DEBUG_ROOT" || mount -t debugfs none "$DEBUG_ROOT" 2>/dev/null || true

_insmod_dvfel() {
  local ko="$1"
  if [ -n "$HDMITX_DRM_SYM" ] && [ -n "$HDMITX_VSIF_SYM" ] &&
     ko_supports_param "$ko" "drm_pkt_sym" && ko_supports_param "$ko" "vsif_pkt_sym"; then
    log "loading $ko with dynamic LTO syms: $HDMITX_DRM_SYM, $HDMITX_VSIF_SYM"
    insmod "$ko" open_driver_fixed=1 fel_composer_mode=1 \
      drm_pkt_sym="$HDMITX_DRM_SYM" vsif_pkt_sym="$HDMITX_VSIF_SYM"
  else
    insmod "$ko" open_driver_fixed=1 fel_composer_mode=1
  fi
}

HDMITX_DRM_SYM=""
HDMITX_VSIF_SYM=""
if discover_hdmitx21_lto_syms; then
  log "discovered hdmitx21 LTO pair: $HDMITX_DRM_SYM, $HDMITX_VSIF_SYM"
else
  log "warn: hdmitx21 LTO pair discovery failed; using module defaults"
fi

if ! grep -q '^dvfel ' "$MODULES_FILE" 2>/dev/null; then
  panic_guard_arm "$LOAD_KO"
  if _insmod_dvfel "$LOAD_KO"; then
    if [ "$LOAD_KO" = "$KO_PATH" ]; then
      log "dvfel loaded ($FW)"
      save_good_ko "$KO_PATH" "$REL" || true
      cmp -s "$KO_PATH" "$MODDIR/dvfel-good.ko" 2>/dev/null || cp "$KO_PATH" "$MODDIR/dvfel-good.ko" 2>/dev/null || true
    else
      log "dvfel loaded fallback $LOAD_KO ($(cat "$DVFEL_VERSION_FILE" 2>/dev/null || true))"
    fi
  else
    log "dvfel refused to load ($FW): $(dmesg | grep -i -E 'dvfel|disagrees|unknown symbol' | tail -3 | tr '\n' ' ')"
    GOOD_KO=$(find_good_ko "$MODDIR" "$REL" || true)
    if [ -n "$GOOD_KO" ] && [ "$GOOD_KO" != "$LOAD_KO" ]; then
      panic_guard_arm "$GOOD_KO"
      if _insmod_dvfel "$GOOD_KO"; then
        LOAD_KO="$GOOD_KO"
        log "dvfel loaded fallback $GOOD_KO ($(cat "$DVFEL_VERSION_FILE" 2>/dev/null || true))"
      else
        rm -f "$PANIC_PENDING"
        exit 0
      fi
    else
      rm -f "$PANIC_PENDING"
      exit 0
    fi
  fi
fi

i=0
_DEV_POLL=$(cfg_val 0.1 "${ONN_DEV_POLL_SLEEP:-}")
while [ ! -e "$DEV_DVFEL" ] && [ "$i" -lt 50 ]; do sleep "$_DEV_POLL"; i=$((i + 1)); done
if [ ! -e "$DEV_DVFEL" ]; then
  log "dvfel loaded but $DEV_DVFEL did not appear"
  rm -f "$PANIC_PENDING"
  exit 0
fi

# As signde's Fire TV module: a base-layer frame may wait briefly for its EL
# (Kodi's EL arrives later than VLC's), longer right after a seek.
printf '1\n' > "$M/wait_el" 2>/dev/null || true
printf '200\n' > "$M/seek_wait_ms" 2>/dev/null || true

apply_sepolicy_live "$MODDIR/common/sepolicy.live.rule" >> "$LOG" 2>&1 || log "warn: apply_sepolicy_live failed"
chmod 666 "$DEV_DVFEL"
chcon u:object_r:dvfel_device:s0 "$DEV_DVFEL" 2>/dev/null || log "warn: chcon $DEV_DVFEL failed"
chcon u:object_r:dvfel_sysfs:s0 "$DVFEL_VERSION_FILE" 2>/dev/null || log "warn: chcon $DVFEL_VERSION_FILE failed"

# Remember the stock engine state so the home screen goes back to exactly that.
cat "$P/dolby_vision_enable" > "$DATA/enable_boot" 2>/dev/null || true
# The badge needs to draw over other apps or post a toast.
_perm_try=0
while [ "$_perm_try" -lt 5 ]; do
  pm grant "$APP" android.permission.POST_NOTIFICATIONS >> "$LOG" 2>&1 || true
  if appops set "$APP" SYSTEM_ALERT_WINDOW allow >> "$LOG" 2>&1; then
    break
  fi
  _perm_try=$((_perm_try + 1))
  [ "$_BOOT_POLL" = "0" ] || sleep "$_BOOT_POLL"
done
log "badge permissions: $(appops get "$APP" SYSTEM_ALERT_WINDOW 2>&1) notifications=$(dumpsys package "$APP" 2>/dev/null | grep -c 'POST_NOTIFICATIONS: granted=true' || true)"

sh "$MODDIR/dvfelctl" apply >> "$LOG" 2>&1 || log "warn: initial dvfelctl apply failed"
if [ "$LOAD_KO" = "$KO_PATH" ]; then
  panic_guard_clear
else
  # Keep panic_count non-zero so subsequent boots stay on fallback until user installs a fix.
  rm -f "$PANIC_PENDING"
fi
sh "$MODDIR/dvfelctl" monitor >> "$LOG" 2>&1 &
