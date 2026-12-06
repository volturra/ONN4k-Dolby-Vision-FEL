#!/system/bin/sh
# Stop monitor, restore PQ/bind-mount state, and clean up module data on uninstall.
MODDIR=$(CDPATH= cd -- "${0%/*}" && pwd)
if [ -f "$MODDIR/common/compat.sh" ]; then
  . "$MODDIR/common/compat.sh"
else
  . "$MODDIR/common/constants.sh"
  DATA=${DATA:-$DEFAULT_DATA_DIR}
fi

if [ -f "$DATA/monitor.pid" ] && [ ! -L "$DATA/monitor.pid" ]; then
  IFS= read -r pid < "$DATA/monitor.pid" 2>/dev/null || true
  case "$pid" in
    ""|*[!0-9]*) ;;
    *) kill "$pid" 2>/dev/null || true ;;
  esac
fi

if [ -f "$MODDIR/common/compat.sh" ]; then
  if [ -f "$PQ_SAVED_FILE" ] && [ ! -L "$PQ_SAVED_FILE" ]; then
    read_pq_saved "$PQ_SAVED_FILE"
    [ -n "$PQ_SAVED_AISR" ] && { set_prop_val "$AISR_PROP" "$PQ_SAVED_AISR" >/dev/null 2>&1 || true; }
    [ -n "$PQ_SAVED_AIPQ" ] && [ -e "$P/aipq_en" ] && { printf '%s\n' "$PQ_SAVED_AIPQ" > "$P/aipq_en" 2>/dev/null || true; }
    [ -n "$PQ_SAVED_DNLP" ] && [ -e "$P/dnlp_en" ] && { printf '%s\n' "$PQ_SAVED_DNLP" > "$P/dnlp_en" 2>/dev/null || true; }
    [ -n "$PQ_SAVED_DNLP2" ] && [ -e "$P/dnlp_en_2" ] && { printf '%s\n' "$PQ_SAVED_DNLP2" > "$P/dnlp_en_2" 2>/dev/null || true; }
    [ -n "$PQ_SAVED_DNLP_DSW" ] && [ -e "$P/dnlp_en_dsw" ] && { printf '%s\n' "$PQ_SAVED_DNLP_DSW" > "$P/dnlp_en_dsw" 2>/dev/null || true; }
  fi
  for target in "$C2_VDEC_LIB" "$C2_STORE_LIB"; do
    if is_bind_mounted "$target"; then
      in_root_mntns umount "$target" 2>/dev/null || in_root_mntns umount -l "$target" 2>/dev/null || true
    fi
  done
fi

rm -rf "$DATA"
