#!/system/bin/sh
# Clean up module state directory when the module is uninstalled.
MODDIR=$(CDPATH= cd -- "${0%/*}" && pwd)
. "$MODDIR/common/constants.sh"
DATA=${DATA:-$DEFAULT_DATA_DIR}
if [ -f "$DATA/monitor.pid" ] && [ ! -L "$DATA/monitor.pid" ]; then
  IFS= read -r pid < "$DATA/monitor.pid" 2>/dev/null || true
  case "$pid" in
    ""|*[!0-9]*) ;;
    *) kill "$pid" 2>/dev/null || true ;;
  esac
fi
rm -rf "$DATA"
