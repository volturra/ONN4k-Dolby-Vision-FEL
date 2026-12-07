#!/usr/bin/env bash
# Build the self-contained static ARMv7 video_patcher binary (zero NDK/libc deps).
# Usage:
#   src/patcher/build.sh [out_path]    -> builds static ARMv7 binary (default: /tmp/video_patcher)
#   src/patcher/build.sh --host <out>  -> builds host ASan+UBSan binary for testing
set -euo pipefail

DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SRC="$DIR/video_patcher.c"
WARN_FLAGS="-Wall -Wextra -Werror -Wconversion -Wshadow"

TMP=""
cleanup() {
  if [ -n "$TMP" ]; then
    rm -f "$TMP"
  fi
}
trap cleanup EXIT

usage() {
  echo "usage: $0 [out_path] | --host <out>" >&2
  exit 2
}

HOST_MODE=0
case "${1:-}" in
--host)
  [ $# -eq 2 ] || usage
  HOST_MODE=1
  OUT="$2"
  ;;
-*)
  usage
  ;;
*)
  [ $# -le 1 ] || usage
  OUT="${1:-/tmp/video_patcher}"
  ;;
esac

OUT_DIR=$(dirname -- "$OUT")
mkdir -p "$OUT_DIR"
TMP=$(mktemp "$OUT_DIR/.video_patcher.tmp.XXXXXX")

if [ "$HOST_MODE" = 1 ]; then
  # shellcheck disable=SC2086
  "${HOST_CC:-clang}" -O2 -g \
    -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer \
    $WARN_FLAGS \
    "$SRC" -o "$TMP"
  chmod 0755 "$TMP"
  mv -f "$TMP" "$OUT"
  TMP=""
  exit 0
fi

find_ndk_bin() {
  local cand
  for base in \
    "${ANDROID_NDK_HOME:-}" \
    "${ANDROID_NDK_ROOT:-}" \
    "${ANDROID_HOME:+${ANDROID_HOME}/ndk/}"* \
    "${ANDROID_SDK_ROOT:+${ANDROID_SDK_ROOT}/ndk/}"* \
    "$HOME/Android/Sdk/ndk/"*; do
    [ -n "$base" ] && [ -d "$base" ] || continue
    cand="$base/toolchains/llvm/prebuilt/linux-x86_64/bin"
    if [ -x "$cand/clang" ] && [ -x "$cand/llvm-strip" ]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

NDK_BIN=$(find_ndk_bin || true)
ARM_CC="${ARM_CC:-${NDK_BIN:+$NDK_BIN/clang}}"
ARM_CC="${ARM_CC:-clang}"
LLVM_STRIP="${LLVM_STRIP:-${NDK_BIN:+$NDK_BIN/llvm-strip}}"
LLVM_STRIP="${LLVM_STRIP:-llvm-strip}"

# shellcheck disable=SC2086
"$ARM_CC" --target=armv7a-linux-androideabi21 -marm -mfloat-abi=soft -mfpu=none -O2 \
  -ffreestanding -DPATCHER_NOSTDLIB \
  -nostdlib -static -fuse-ld=lld \
  -fno-builtin -fno-stack-protector -ftrivial-auto-var-init=zero \
  -fno-asynchronous-unwind-tables -fno-unwind-tables \
  -ffunction-sections -fdata-sections \
  $WARN_FLAGS \
  -Wl,--gc-sections,--build-id=none,-z,noexecstack,-z,max-page-size=4096 \
  "$SRC" -o "$TMP"

"$LLVM_STRIP" --strip-all "$TMP"
chmod 0755 "$TMP"

# Fail-closed static ARMv7 ELF32 verification
python3 -I - "$TMP" <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as f:
    data = f.read()
if len(data) < 52 or data[:4] != b"\x7fELF":
    sys.exit("not an ELF binary")
if data[4] != 1 or data[5] != 1:
    sys.exit("expected little-endian ELF32")
e_type, e_machine, _, e_entry, e_phoff, _, _, e_ehsize, e_phentsize, e_phnum = struct.unpack_from("<HHIIIIIHHH", data, 16)
if e_type != 2 or e_machine != 40 or e_entry == 0:
    sys.exit(f"unexpected ELF header: type={e_type} machine={e_machine} entry={e_entry:#x}")
for i in range(e_phnum):
    p_type, = struct.unpack_from("<I", data, e_phoff + i * e_phentsize)
    if p_type in (2, 3):  # PT_DYNAMIC / PT_INTERP
        sys.exit(f"binary is not purely static (found phdr p_type={p_type})")
print(f"Verified static ARMv7 video_patcher ({len(data)} bytes)")
PY

mv -f "$TMP" "$OUT"
TMP=""
ls -l "$OUT"