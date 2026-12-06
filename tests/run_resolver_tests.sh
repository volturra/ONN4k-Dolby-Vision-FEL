#!/usr/bin/env bash
# Compile and run host ASan+UBSan tests for src/fel/onn/dyn_resolve.h.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/dvfel_res_test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

HOST_CC="${HOST_CC:-clang}"
BIN="$TMP/test_resolver"

"$HOST_CC" -std=gnu11 -O2 -g \
  -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer \
  -Wall -Wextra -Werror -Wconversion -Wshadow \
  "$REPO/tests/test_resolver.c" -o "$BIN"

"$BIN"
