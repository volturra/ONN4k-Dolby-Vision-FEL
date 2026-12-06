#!/usr/bin/env bash
# Builds player/build/dvstock.dex: reads or re-enables the stock Dolby Vision setting through the
# vendor systemcontrol API (run by `dvfelctl stockdv`). No dependency on the vendor jar at build time.
set -euo pipefail
P=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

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

O=$P/build/dvstock
rm -rf "$O"; mkdir -p "$O/classes" "$O/dex"
javac --release 11 -nowarn -cp "$JAR" -d "$O/classes" "$P/dvstock/DvStock.java"
java -cp "$R8_JAR" com.android.tools.r8.D8 --release --min-api 26 --lib "$JAR" --output "$O/dex" "$O/classes/DvStock.class"
cp "$O/dex/classes.dex" "$P/build/dvstock.dex"
ls -l "$P/build/dvstock.dex"
