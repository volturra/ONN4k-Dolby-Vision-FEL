#!/usr/bin/env bash
# Compile and run host ASan+UBSan tests for src/patcher/video_patcher.c.
# Set REAL_VDEC_SO and REAL_STORE_SO to also verify real pulled device binaries + objdump.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/dvfel_vp_test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

VP_HOST="$TMP/video_patcher_host"
TEST_BIN="$TMP/test_video_patcher"
HOST_CC="${HOST_CC:-clang}"

bash "$REPO/src/patcher/build.sh" --host "$VP_HOST"
"$HOST_CC" -O2 -g \
  -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer \
  -Wall -Wextra -Werror \
  "$REPO/tests/test_video_patcher.c" -o "$TEST_BIN"

mkdir -p "$TMP/work"
"$TEST_BIN" "$VP_HOST" "$TMP/work"

# Optional llvm-objdump check on real patched outputs
if [ -n "${REAL_VDEC_SO:-}" ] && [ -n "${REAL_STORE_SO:-}" ]; then
  OBJDUMP="${LLVM_OBJDUMP:-}"
  NM="${LLVM_NM:-}"
  if [ -z "$OBJDUMP" ]; then
    for cand in "$HOME/Android/Sdk/ndk/"*/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-objdump; do
      [ -x "$cand" ] && OBJDUMP="$cand" && break
    done
  fi
  if [ -z "$NM" ] && [ -n "$OBJDUMP" ]; then
    cand="${OBJDUMP%/*}/llvm-nm"
    [ -x "$cand" ] && NM="$cand"
  fi
  if [ -n "$OBJDUMP" ] && [ -x "$OBJDUMP" ] && [ -n "$NM" ] && [ -x "$NM" ]; then
    VDEC_VA=$("$NM" -D "$TMP/work/real_vdec_patched.so" | awk '/_ZN7android15C2VdecComponent8IntfImpl18onDvheDeclareParamEv/{print "0x"$1; exit}')
    DIS_VDEC=$("$OBJDUMP" --triple=thumbv7-none-linux-androideabi -d \
      --start-address="$((VDEC_VA))" --stop-address="$((VDEC_VA + 0x100))" \
      "$TMP/work/real_vdec_patched.so")
    printf '%s\n' "$DIS_VDEC" | grep -q 'movw.*#0x8007' || {
      echo "[FAIL] objdump missing movw #0x8007 in real patched vdec" >&2
      exit 1
    }
    printf '%s\n' "$DIS_VDEC" | grep -q 'add\.w.*r0, r10, #0x1' || {
      echo "[FAIL] objdump missing add.w r0, r10, #0x1 in real patched vdec" >&2
      exit 1
    }
    STORE_VA=$("$NM" -D "$TMP/work/real_store_patched.so" | awk '/_ZN7android17C2VdecCodecConfig20JsonValueToCodecsMapERN4Json5ValueE/{print "0x"$1; exit}')
    DIS_STORE=$("$OBJDUMP" --triple=thumbv7-none-linux-androideabi -d \
      --start-address="$((STORE_VA))" --stop-address="$((STORE_VA + 0x120))" \
      "$TMP/work/real_store_patched.so")
    CONT_HEX=$(printf '%s\n' "$DIS_STORE" | awk '/cmp\.w[[:space:]]+r10,[[:space:]]+#0xf/{gsub(":","",$1); print $1; exit}')
    printf '%s\n' "$DIS_STORE" | grep -q "beq\.w.*0x$CONT_HEX" || {
      echo "[FAIL] objdump missing beq.w 0x$CONT_HEX in real patched store" >&2
      exit 1
    }
    echo "[PASS] llvm-objdump verified exact Thumb-2 instructions on real patched binaries"
  fi
fi
