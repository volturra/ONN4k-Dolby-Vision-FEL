#!/usr/bin/env bash
# Package the Magisk/KernelSU/APatch module zip without mutating tracked module source dirs.
set -euo pipefail
R=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
M=$R/magisk/onn_dvfel
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/onn_dvfel_stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT

cp -a "$M/." "$STAGE/"
cp "$R/dist/dvfel.ko" "$STAGE/dvfel.ko"
bash "$R/src/patcher/build.sh" "$STAGE/bin/video_patcher"
sed 's#^  SAVED=/data/local/tmp/lldv.saved#  SAVED=/data/adb/onn_dvfel/lldv.saved#' \
  "$R/tests/lldv_setup_device.sh" > "$STAGE/lldv_setup.sh"
grep -q '^  SAVED=/data/adb/onn_dvfel/lldv.saved' "$STAGE/lldv_setup.sh"
mkdir -p "$STAGE/system/app/DvfelSettings"
cp "$R/player/build/DvfelSettings.apk" "$STAGE/system/app/DvfelSettings/DvfelSettings.apk"
cp "$R/player/build/dvstock.dex" "$STAGE/dvstock.dex"

for f in post-fs-data.sh service.sh dvfelctl lldv_setup.sh customize.sh uninstall.sh common/constants.sh common/compat.sh; do
  sh -n "$STAGE/$f"
done

OUT=$R/dist/onn-dvfel-magisk-$(grep ^version= "$STAGE/module.prop" | cut -d= -f2).zip
rm -f "$OUT"
python3 -I - "$STAGE" "$OUT" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for d, _, files in os.walk(src):
        for f in sorted(files):
            p = os.path.join(d, f)
            z.write(p, os.path.relpath(p, src))
PY
python3 -I -c "import sys,zipfile; [print(i.filename, i.file_size) for i in zipfile.ZipFile(sys.argv[1]).infolist()]" "$OUT"
sha256sum "$OUT"
