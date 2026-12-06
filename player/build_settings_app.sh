#!/usr/bin/env bash
# Build the Dolby Vision FEL settings app (plain Java, no Gradle).
set -euo pipefail
P=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
A=$P/settings-app

find_sdk() {
  for cand in "$P/sdk" "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Android/Sdk"; do
    if [ -n "$cand" ] && [ -d "$cand/build-tools" ] && [ -d "$cand/platforms" ]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

SDK=$(find_sdk) || { echo "ERROR: Android SDK not found (set ANDROID_HOME or place in $P/sdk)" >&2; exit 1; }
BT=$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)
JAR=""
for cand in "$SDK"/platforms/android-34/android.jar "$SDK"/platforms/*/android.jar; do
  if [ -f "$cand" ]; then
    JAR=$cand
    break
  fi
done
[ -f "$JAR" ] || { echo "ERROR: android.jar not found in $SDK/platforms" >&2; exit 1; }
R8_JAR=""
for cand in "$P/sdk/r8/r8.jar" "$BT/lib/d8.jar"; do
  if [ -f "$cand" ]; then
    R8_JAR=$cand
    break
  fi
done
[ -n "$R8_JAR" ] || { echo "ERROR: neither r8.jar nor d8.jar found" >&2; exit 1; }

O=$P/build/settings
rm -rf "$O"; mkdir -p "$O/classes" "$O/res/drawable" "$O/dex"

# Banner and icon drawn at build time into staging dir so no binary art dirties git.
FONT=$(fc-match -f '%{file}' 'DejaVu Sans:bold' 2>/dev/null || true)
FONT_ARG=${FONT:+fontfile=$FONT:}
ffmpeg -v error -y -f lavfi -i color=c=0x101828:s=320x180 -frames:v 1 \
  -vf "drawtext=${FONT_ARG}text='Dolby Vision':fontcolor=white:fontsize=34:x=(w-tw)/2:y=52,drawtext=${FONT_ARG}text='FEL settings':fontcolor=0x78B4FF:fontsize=28:x=(w-tw)/2:y=100" \
  "$O/res/drawable/banner.png"
ffmpeg -v error -y -f lavfi -i color=c=0x101828:s=192x192 -frames:v 1 \
  -vf "drawtext=${FONT_ARG}text='FEL':fontcolor=0x78B4FF:fontsize=72:x=(w-tw)/2:y=(h-th)/2" \
  "$O/res/drawable/icon.png"

"$BT/aapt2" compile --dir "$O/res" -o "$O/res.zip"
"$BT/aapt2" link -I "$JAR" --manifest "$A/AndroidManifest.xml" -o "$O/base.apk" "$O/res.zip"
javac --release 11 -nowarn -XDstringConcat=inline -cp "$JAR" -d "$O/classes" $(find "$A/src" -name '*.java')
java -cp "$R8_JAR" com.android.tools.r8.D8 --release --min-api 26 --lib "$JAR" --output "$O/dex" $(find "$O/classes" -name '*.class')
python3 -I -c "import sys,zipfile; zipfile.ZipFile(sys.argv[1],'a',zipfile.ZIP_DEFLATED).write(sys.argv[2],'classes.dex')" "$O/base.apk" "$O/dex/classes.dex"
"$BT/zipalign" -f -p 4 "$O/base.apk" "$O/aligned.apk"
KS=$P/debug.keystore
if [ ! -f "$KS" ]; then
  keytool -genkeypair -v -keystore "$KS" -storepass android -alias androiddebugkey \
    -keypass android -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
fi
"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
  --out "$P/build/DvfelSettings.apk" "$O/aligned.apk"
"$BT/apksigner" verify "$P/build/DvfelSettings.apk" && echo "settings APK ok: $P/build/DvfelSettings.apk"
