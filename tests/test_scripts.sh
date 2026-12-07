#!/usr/bin/env bash
# Host unit tests for ONN4k-Dolby-Vision-FEL Magisk/KernelSU/APatch scripts.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MOD_SRC="$REPO/magisk/onn_dvfel"
LLDV_SRC="$REPO/tests/lldv_setup_device.sh"

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
err() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1"; }

assert_eq() {
  local got="$1" want="$2" msg="$3"
  if [ "$got" = "$want" ]; then ok "$msg"; else err "$msg (got='$got', want='$want')"; fi
}

assert_file() {
  if [ -e "$1" ]; then ok "$2"; else err "$2 (missing $1)"; fi
}

assert_no_file() {
  if [ ! -e "$1" ]; then ok "$2"; else err "$2 (unexpected $1)"; fi
}

assert_grep() {
  if grep -qE "$1" "$2" 2>/dev/null; then ok "$3"; else err "$3 (pattern '$1' not in $2)"; fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/dvfel_script_test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

make_env() {
  local name="$1"
  local E="$TMP/$name"
  mkdir -p "$E/mod/common" "$E/mod/bin" "$E/bin" "$E/data" "$E/app/files" \
    "$E/sys_aml" "$E/sys_hdmitx" "$E/sys_dvfel" "$E/proc" "$E/debug" "$E/adb/magisk" \
    "$E/vendor_lib"
  cp -a "$MOD_SRC/." "$E/mod/"
  cp "$LLDV_SRC" "$E/mod/lldv_setup.sh"
  : > "$E/mod/dvfel.ko"
  chmod 0755 "$E/mod/post-fs-data.sh" "$E/mod/service.sh" "$E/mod/dvfelctl" "$E/mod/lldv_setup.sh"

  printf 'jarvis2\n' > "$E/prop_dev"
  printf '5.15.196-android14-11-g3d26c188ef7e-ab14657224\n' > "$E/prop_rel"
  printf '15640252\n' > "$E/prop_fw"
  printf '1\n' > "$E/prop_boot"
  printf 'true\n' > "$E/prop_aisr"
  printf 'boot-111\n' > "$E/proc/boot_id"
  : > "$E/proc/modules"
  cat > "$E/proc/kallsyms" <<'EOF'
ffffffc001900000 t hdmitx21_clear_packets.17779c1af08c73f32d908178815cddfb	[aml_media]
ffffffc001900100 t hdmitx_set_drm_pkt.17779c1af08c73f32d908178815cddfb	[aml_media]
ffffffc001900200 t hdmitx_set_vsif_pkt.17779c1af08c73f32d908178815cddfb	[aml_media]
ffffffc001900250 t hdmitx_set_drm_pkt.17779c1af08c73f32d908178815cddfb.cfi_jt	[aml_media]
ffffffc001900300 b hdmitx_set_drm_pkt.DRM_DB	[aml_media]
ffffffc001901000 t frl_tx_pin_swap_set	[aml_media]
ffffffc001901100 t hdmitx_set_drm_pkt.2ee689fe416b4f4bbab20c19ca97a461	[aml_media]
ffffffc001901200 t hdmitx_set_vsif_pkt.2ee689fe416b4f4bbab20c19ca97a461	[aml_media]
EOF
  printf '10 1 0:1 / /vendor rw - ext4 /dev/block/vendor rw\n' > "$E/proc/mountinfo"
  printf '123.45 67.89\n' > "$E/proc/uptime"
  printf '2160p60hz\n' > "$E/display_mode"
  printf 'current dv_mode = BYPASS\n' > "$E/dv_mode"
  printf 'fixes session 0\n' > "$E/debug/stats"
  printf '0 0 none 0\n' > "$E/debug/dvstream"
  printf 'Y\n' > "$E/sys_aml/dolby_vision_enable"
  printf '1\n' > "$E/sys_aml/dolby_vision_policy"
  printf '5\n' > "$E/sys_aml/dolby_vision_mode"
  printf '0\n' > "$E/sys_aml/dolby_vision_ll_policy"
  printf '0\n' > "$E/sys_aml/dv_ll_output_mode"
  printf '0\n' > "$E/sys_aml/force_vsvdb"
  printf '0\n' > "$E/sys_aml/dolby_vision_status"
  printf '127\n' > "$E/sys_aml/aipq_en"
  printf '0\n' > "$E/sys_aml/dnlp_en"
  printf '1\n' > "$E/sys_aml/dnlp_en_2"
  printf '1\n' > "$E/sys_aml/dnlp_en_dsw"
  printf 'STOCK_VDEC\n' > "$E/vendor_lib/libcodec2_aml_video_decoder.so"
  printf 'STOCK_STORE\n' > "$E/vendor_lib/libvendor_c2componentstore.so"
  printf '2026.12.04.1\n' > "$E/dvfel_version"
  printf '422,12bit\n444,8bit\n' > "$E/sys_hdmitx/dc_cap"
  printf 'SMPTE ST 2084: 1\n' > "$E/sys_hdmitx/hdr_cap"
  printf '2160p60hz\n2160p50hz\n' > "$E/sys_hdmitx/disp_cap"
  printf '422,12bit\n' > "$E/sys_hdmitx/attr"
  printf 'Attr out: 444,8bit\n' > "$E/sys_hdmitx/hdmitx_basic_config"
  printf 'HDR10-GAMMA_ST2084\n' > "$E/sys_hdmitx/hdmi_hdr_status"
  # 256-byte zero EDID (no DV)
  python3 -c "print('00'*256)" > "$E/sys_hdmitx/rawedid"
  printf '' > "$E/env_block"
  : > "$E/calls.log"

  # Create standard mock commands
  cat > "$E/bin/getprop" <<EOF
#!/bin/sh
case "\$1" in
  ro.product.device) cat "$E/prop_dev";;
  ro.build.version.incremental) cat "$E/prop_fw";;
  sys.boot_completed) cat "$E/prop_boot";;
  persist.vendor.sys.aisr) cat "$E/prop_aisr";;
  *) echo "";;
esac
EOF
  cat > "$E/bin/setprop" <<EOF
#!/bin/sh
echo "setprop \$*" >> "$E/calls.log"
if [ "\$1" = "persist.vendor.sys.aisr" ]; then
  printf '%s\n' "\$2" > "$E/prop_aisr"
fi
exit 0
EOF
  cat > "$E/bin/uname" <<EOF
#!/bin/sh
[ "\${1:-}" = "-r" ] && cat "$E/prop_rel" || echo "Linux"
EOF
  cat > "$E/bin/insmod" <<EOF
#!/bin/sh
echo "insmod \$*" >> "$E/calls.log"
[ -f "$E/fail_insmod" ] && exit 1
echo "dvfel 16384 0 - Live 0x0" >> "$E/proc/modules"
: > "$E/dev_dvfel"
: > "$E/sys_dvfel/wait_el"
: > "$E/sys_dvfel/seek_wait_ms"
: > "$E/sys_dvfel/lldv_hdr10"
: > "$E/sys_dvfel/lldv_force_422"
printf '499\n' > "$E/sys_dvfel/lldv_peak_nits"
: > "$E/sys_dvfel/lldv_meta"
: > "$E/sys_dvfel/lldv_limit_nits"
exit 0
EOF
  cat > "$E/bin/chcon" <<EOF
#!/bin/sh
echo "chcon \$*" >> "$E/calls.log"
if [ -f "$E/fail_chcon_once" ]; then
  rm -f "$E/fail_chcon_once"
  exit 1
fi
exit 0
EOF
  cat > "$E/bin/sepolicy_tool" <<EOF
#!/bin/sh
echo "sepolicy \$*" >> "$E/calls.log"
exit 0
EOF
  cat > "$E/bin/mount" <<EOF
#!/bin/sh
echo "mount \$*" >> "$E/calls.log"
if [ "\${1:-}" = "-o" ] && [ "\${2:-}" = "bind" ]; then
  src="\$3"; dst="\$4"
  cp "\$src" "\$dst"
  awk -v t="\$dst" '\$5 != t { print }' "$E/proc/mountinfo" > "$E/proc/mountinfo.tmp"
  printf '99 10 0:2 %s %s ro - ext4 /dev/block/userdata rw\n' "\$src" "\$dst" >> "$E/proc/mountinfo.tmp"
  mv -f "$E/proc/mountinfo.tmp" "$E/proc/mountinfo"
fi
exit 0
EOF
  cat > "$E/bin/umount" <<EOF
#!/bin/sh
echo "umount \$*" >> "$E/calls.log"
tgt="\${1:-}"
[ "\$tgt" = "-l" ] && tgt="\${2:-}"
awk -v t="\$tgt" '\$5 != t { print }' "$E/proc/mountinfo" > "$E/proc/mountinfo.tmp"
mv -f "$E/proc/mountinfo.tmp" "$E/proc/mountinfo"
case "\$tgt" in
  *libcodec2_aml_video_decoder.so) printf 'STOCK_VDEC\n' > "\$tgt" ;;
  *libvendor_c2componentstore.so) printf 'STOCK_STORE\n' > "\$tgt" ;;
esac
exit 0
EOF
  cat > "$E/mod/bin/video_patcher" <<EOF
#!/bin/sh
echo "video_patcher \$*" >> "$E/calls.log"
[ -f "$E/fail_video_patcher" ] && exit 1
case "\$1" in
  check-dvp7)
    if grep -q 'PATCHED_VDEC' "\$2" 2>/dev/null; then echo patched; exit 0; fi
    if grep -q 'STOCK_VDEC' "\$2" 2>/dev/null; then echo stock; exit 0; fi
    exit 1;;
  check-vc1)
    if grep -q 'PATCHED_STORE' "\$2" 2>/dev/null; then echo patched; exit 0; fi
    if grep -q 'STOCK_STORE' "\$2" 2>/dev/null; then echo stock; exit 0; fi
    exit 1;;
  patch-dvp7)
    grep -q 'PATCHED_VDEC' "\$2" 2>/dev/null && exit 3
    grep -q 'STOCK_VDEC' "\$2" 2>/dev/null || exit 1
    printf 'PATCHED_VDEC\n' > "\$3"
    exit 0;;
  patch-vc1)
    grep -q 'PATCHED_STORE' "\$2" 2>/dev/null && exit 3
    grep -q 'STOCK_STORE' "\$2" 2>/dev/null || exit 1
    printf 'PATCHED_STORE\n' > "\$3"
    exit 0;;
  *) exit 2;;
esac
EOF
  for cmd in mountpoint pm appops dumpsys dmesg cmd am settings app_process; do
    cat > "$E/bin/$cmd" <<EOF
#!/bin/sh
echo "$cmd \$*" >> "$E/calls.log"
exit 0
EOF
  done
  chmod +x "$E/bin/"* "$E/mod/bin/video_patcher"
  printf '%s\n' "$E"
}

run_in_env() {
  local E="$1"; shift
  ONN_DVFEL_TEST_MODE=1 \
  PATH="$E/bin:$PATH" \
  SYS_BIN="/bin" \
  PROC_ROOT="$E/proc" \
  SYS_ROOT="$E" \
  ADB_ROOT="$E/adb" \
  DATA="$E/data" \
  APP="org.dvfel.settings" \
  APPDIR="$E/app/files" \
  AML_PARAMS_DIR="$E/sys_aml" \
  HDMITX_DIR="$E/sys_hdmitx" \
  DVFEL_PARAMS_DIR="$E/sys_dvfel" \
  DISPLAY_MODE_FILE="$E/display_mode" \
  DV_MODE_FILE="$E/dv_mode" \
  DEBUG_DIR="$E/debug" \
  DEV_DVFEL="$E/dev_dvfel" \
  DVFEL_VERSION_FILE="$E/dvfel_version" \
  MODULES_FILE="$E/proc/modules" \
  BOOT_ID_FILE="$E/proc/boot_id" \
  ENV_BLOCK="$E/env_block" \
  VENDOR_LIB_DIR="$E/vendor_lib" \
  MOUNTINFO_FILE="$E/proc/mountinfo" \
  KALLSYMS_FILE="$E/proc/kallsyms" \
  SEPOLICY_TOOL="$E/bin/sepolicy_tool" \
  ONN_BOOT_POLL_SLEEP=0 \
  ONN_BOOT_SETTLE_SLEEP=0 \
  ONN_DEV_POLL_SLEEP=0 \
  ONN_LLDV_EDID_SLEEP=0 \
  ONN_LLDV_MODE_SLEEP=0 \
  ONN_LLDV_CLEAR_SLEEP=0 \
  "$@"
}

# 1. Static checks
assert_grep 'android:name=".BadgeReceiver" android:exported="false"' \
  "$REPO/player/settings-app/AndroidManifest.xml" "BadgeReceiver is not exported"
assert_no_file "$MOD_SRC/sepolicy.rule" "no static top-level sepolicy.rule (avoids early-boot stall)"
assert_grep '^allow untrusted_app_all dvfel_device chr_file' \
  "$MOD_SRC/common/sepolicy.live.rule" "sepolicy.live.rule grants untrusted_app_all dvfel_device"

# 2. customize.sh tests (Magisk & KernelSU, supported & unsupported, panic_guard_reset)
E1=$(make_env customize_ok)
printf 'locked\n' > "$E1/data/locked_out"
printf '2\n' > "$E1/data/panic_count"
: > "$E1/mod/disable"
OUT=$(run_in_env "$E1" env MOCK_MANAGER=kernelsu sh -c '
  MODPATH="'"$E1"'/mod"
  ui_print() { echo "UI: $*"; }
  abort() { echo "ABORT: $*" >&2; exit 1; }
  set_perm_recursive() { :; }
  set_perm() { :; }
  . "$MODPATH/customize.sh"
')
assert_eq "$(echo "$OUT" | grep -c 'Root manager: kernelsu')" "1" "customize.sh reports KernelSU manager"
assert_no_file "$E1/data/locked_out" "customize.sh clears prior panic locked_out"
assert_no_file "$E1/mod/disable" "customize.sh clears prior disable marker"
assert_eq "$(cat "$E1/data/panic_count")" "0" "customize.sh resets panic_count to 0"

E1B=$(make_env customize_bad_dev)
printf 'otherbox\n' > "$E1B/prop_dev"
if run_in_env "$E1B" sh -c '
  MODPATH="'"$E1B"'/mod"
  ui_print() { :; }
  abort() { echo "ABORT: $*" >&2; exit 1; }
  set_perm_recursive() { :; }
  set_perm() { :; }
  . "$MODPATH/customize.sh"
' 2>"$E1B/err.txt"; then
  err "customize.sh should reject wrong ro.product.device"
else
  assert_grep 'unsupported device' "$E1B/err.txt" "customize.sh rejects unsupported device"
fi

# 3. service.sh normal boot & live sepolicy fallback
E2=$(make_env service_normal)
: > "$E2/fail_chcon_once"
# Mock dvfelctl so monitor doesn't linger in background
cat > "$E2/mod/dvfelctl" <<'EOF'
#!/bin/sh
echo "dvfelctl $*" >> "$(dirname "$0")/../calls.log"
exit 0
EOF
chmod +x "$E2/mod/dvfelctl"
run_in_env "$E2" sh "$E2/mod/service.sh"
assert_file "$E2/data/dvfel-good.ko" "service.sh persists good ko in DATA"
assert_no_file "$E2/data/insmod.pending" "service.sh clears insmod.pending on clean load"
assert_eq "$(cat "$E2/data/panic_count")" "0" "service.sh resets panic_count to 0 on clean load"
assert_grep 'sepolicy --live --apply' "$E2/calls.log" "service.sh applies common/sepolicy.live.rule live"

# 4. service.sh panic recovery (1st panic falls back to dvfel-good.ko, 2nd panic locks out)
E3=$(make_env service_panic)
printf 'good-ko\n' > "$E3/data/dvfel-good.ko"
printf '5.15.196-android14-11-g3d26c188ef7e-ab14657224\n' > "$E3/data/dvfel-good.rel"
printf 'new-bad-ko\n' > "$E3/mod/dvfel.ko"
printf 'boot-000\n%s/mod/dvfel.ko\n' "$E3" > "$E3/data/insmod.pending"
printf '0\n' > "$E3/data/panic_count"
cat > "$E3/mod/dvfelctl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$E3/mod/dvfelctl"
run_in_env "$E3" sh "$E3/mod/service.sh"
assert_grep "insmod $E3/data/dvfel-good.ko" "$E3/calls.log" "1st boot panic triggers fallback to DATA/dvfel-good.ko"
assert_eq "$(cat "$E3/data/panic_count")" "1" "1st panic keeps panic_count=1 so next boot still uses fallback"
assert_no_file "$E3/data/insmod.pending" "fallback run clears insmod.pending"

# Simulate 2nd boot panic with insmod.pending left behind from boot-111 -> reboot as boot-222
printf 'boot-111\n%s/data/dvfel-good.ko\n' "$E3" > "$E3/data/insmod.pending"
printf 'boot-222\n' > "$E3/proc/boot_id"
: > "$E3/proc/modules"
: > "$E3/calls.log"
run_in_env "$E3" sh "$E3/mod/service.sh"
assert_file "$E3/data/locked_out" "2nd distinct-boot panic activates lockout"
assert_file "$E3/mod/disable" "2nd panic creates disable marker"
assert_eq "$(grep -c '^insmod ' "$E3/calls.log" || true)" "0" "locked-out module refuses insmod"

# 5. Same boot_id must NOT false-trigger panic_count
E4=$(make_env same_boot)
printf 'good-ko\n' > "$E4/data/dvfel-good.ko"
printf '5.15.196-android14-11-g3d26c188ef7e-ab14657224\n' > "$E4/data/dvfel-good.rel"
printf 'new-ko\n' > "$E4/mod/dvfel.ko"
printf 'boot-111\n%s/mod/dvfel.ko\n' "$E4" > "$E4/data/insmod.pending"
printf '0\n' > "$E4/data/panic_count"
cat > "$E4/mod/dvfelctl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$E4/mod/dvfelctl"
run_in_env "$E4" sh "$E4/mod/service.sh"
assert_grep "insmod $E4/mod/dvfel.ko" "$E4/calls.log" "same boot_id does not false-trigger panic fallback"

# 6. dvfelctl injection & app_put symlink tests + EDID parser
E5=$(make_env dvfelctl_sec)
printf 'MODE=$(touch %s/pwned_conf)\nNITS=578\nWHEN=content\n' "$E5" > "$E5/data/settings.conf"
GET_OUT=$(run_in_env "$E5" sh "$E5/mod/dvfelctl" get)
assert_no_file "$E5/pwned_conf" "dvfelctl load() does not execute shell in settings.conf"
assert_eq "$(printf '%s\n' "$GET_OUT" | grep '^NITS=')" "NITS=578" "dvfelctl load() still parses valid NITS"

# Test set_keys reject invalid
if run_in_env "$E5" sh "$E5/mod/dvfelctl" set "MODE=evil\$(id)" 2>/dev/null; then
  err "dvfelctl set should reject invalid MODE"
else
  ok "dvfelctl set rejects invalid MODE"
fi

# Test app_put symlink attack: pre-existing symlink at APPDIR/status.txt -> $E5/secret must NOT overwrite secret
printf 'TOP_SECRET\n' > "$E5/secret"
ln -s "$E5/secret" "$E5/app/files/status.txt"
: > "$E5/sys_dvfel/lldv_hdr10"
run_in_env "$E5" sh "$E5/mod/dvfelctl" app-status force
assert_eq "$(cat "$E5/secret")" "TOP_SECRET" "app_put does not overwrite symlink target"
if [ -L "$E5/app/files/status.txt" ]; then
  err "app_put left symlink in place"
else
  ok "app_put replaced symlink safely with regular status.txt"
fi

# Test app_request symlink rejection
ln -s "$E5/secret" "$E5/app/files/request.conf"
run_in_env "$E5" sh "$E5/mod/dvfelctl" app-request
assert_no_file "$E5/data/last_req" "app_request ignores symlink request.conf"

# Test edid_has_dv with synthetic CTA-861 Dolby V0 VSVDB (tag 7 ext=1, OUI 00-D0-46, len=25)
DV_EDID=$(python3 - <<'PY'
b = bytearray(256)
b[128] = 0x02  # CTA-861 ext
b[130] = 4 + 26 # d = offset after DTD start (26 bytes data block)
# Header: tag 7 (0xE0) | len=25 (0x19) -> 0xF9; ext tag 0x01; OUI 46 d0 00
b[132] = 0xF9
b[133] = 0x01
b[134] = 0x46
b[135] = 0xD0
b[136] = 0x00
print(b.hex())
PY
)
if printf '%s' "$DV_EDID" | run_in_env "$E5" sh "$E5/mod/dvfelctl" edid-has-dv; then
  ok "edid_has_dv detects V0 (25-byte, 0xf9) Dolby Vision VSVDB"
else
  err "edid_has_dv failed on V0 Dolby Vision VSVDB"
fi
if python3 -c "print('00'*256)" | run_in_env "$E5" sh "$E5/mod/dvfelctl" edid-has-dv; then
  err "edid_has_dv false positive on blank EDID"
else
  ok "edid_has_dv returns non-zero on non-DV EDID"
fi

# Test app_put directory obstruction: pre-existing dir at APPDIR/status.txt is safely replaced
rm -f "$E5/app/files/status.txt"
mkdir -p "$E5/app/files/status.txt"
run_in_env "$E5" sh "$E5/mod/dvfelctl" app-status force
if [ -f "$E5/app/files/status.txt" ] && [ ! -d "$E5/app/files/status.txt" ]; then
  ok "app_put replaced obstructing directory safely"
else
  err "app_put failed with directory obstruction"
fi

# Test uninstall.sh removes DATA state cleanly
E7=$(make_env uninstall_clean)
printf '1\n' > "$E7/data/locked_out"
run_in_env "$E7" sh "$E7/mod/uninstall.sh"
assert_no_file "$E7/data" "uninstall.sh cleans DATA state directory"

# 7. lldv_setup.sh safe SAVED parser + preflight check
E6=$(make_env lldv_sec)
printf 'LL=0\nOUT=$(touch %s/pwned_lldv)\nEN=Y\nPOL=1\n' "$E6" > "$E6/lldv.saved"
run_in_env "$E6" env LLDV_SAVED="$E6/lldv.saved" sh "$E6/mod/lldv_setup.sh" restore >/dev/null
assert_no_file "$E6/pwned_lldv" "lldv_setup.sh restore does not execute shell in lldv.saved"
run_in_env "$E6" sh "$E6/mod/lldv_setup.sh" check | grep -q 'SUPPORTED: 422,12bit' \
  && ok "lldv_setup.sh check reports SUPPORTED on 422,12bit HDR10 sink" \
  || err "lldv_setup.sh check failed"

# 8. Opt-in DV_P7, VC1_HW, PQ_PURIST, post-fs-data.sh, and uninstall.sh restoration
E8=$(make_env video_pq_opts)
# Default fast-exit in post-fs-data.sh when DV_P7=0 and VC1_HW=0
run_in_env "$E8" sh "$E8/mod/post-fs-data.sh"
if grep -q 'video_patcher' "$E8/calls.log"; then
  err "post-fs-data.sh should not invoke video_patcher when DV_P7=0 and VC1_HW=0"
else
  ok "post-fs-data.sh fast-exits on stock defaults (DV_P7=0 VC1_HW=0)"
fi

# Reject invalid opt-in values
if run_in_env "$E8" sh "$E8/mod/dvfelctl" set DV_P7=2 2>/dev/null; then
  err "dvfelctl set should reject DV_P7=2"
else
  ok "dvfelctl set rejects invalid DV_P7=2"
fi

# Enable Purist PQ -> snapshots and disables AISR/AIPQ/DNLP, then restores on PQ_PURIST=0
run_in_env "$E8" sh "$E8/mod/dvfelctl" set PQ_PURIST=1
run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-pq
assert_eq "$(cat "$E8/prop_aisr")" "false" "apply-pq sets persist.vendor.sys.aisr=false"
assert_eq "$(cat "$E8/sys_aml/aipq_en")" "0" "apply-pq sets aipq_en=0"
assert_eq "$(cat "$E8/sys_aml/dnlp_en_2")" "0" "apply-pq sets dnlp_en_2=0"
assert_eq "$(cat "$E8/sys_aml/dnlp_en_dsw")" "0" "apply-pq sets dnlp_en_dsw=0"
assert_file "$E8/data/pq.saved" "apply-pq snapshots stock PQ values"
ST_PQ=$(run_in_env "$E8" sh "$E8/mod/dvfelctl" status)
assert_eq "$(printf '%s\n' "$ST_PQ" | grep '^pq_purist_active=')" "pq_purist_active=1" "status reports pq_purist_active=1"

run_in_env "$E8" sh "$E8/mod/dvfelctl" set PQ_PURIST=0
run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-pq
assert_eq "$(cat "$E8/prop_aisr")" "true" "apply-pq restores persist.vendor.sys.aisr=true"
assert_eq "$(cat "$E8/sys_aml/aipq_en")" "127" "apply-pq restores aipq_en=127"
assert_eq "$(cat "$E8/sys_aml/dnlp_en_2")" "1" "apply-pq restores dnlp_en_2=1"
assert_no_file "$E8/data/pq.saved" "apply-pq removes pq.saved after restore"

# Symlink / injection safety on pq.saved
printf 'AISR=$(touch %s/pwned_pq)\nAIPQ_EN=999;id\n' "$E8" > "$E8/data/pq.saved"
run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-pq
assert_no_file "$E8/pwned_pq" "read_pq_saved does not execute shell in pq.saved"

# Enable DV_P7=1 & VC1_HW=1 via app_request + apply-video
cat > "$E8/app/files/request.conf" <<'EOF'
DV_P7=1
VC1_HW=1
PQ_PURIST=1
REQ=901
EOF
: > "$E8/calls.log"
run_in_env "$E8" sh "$E8/mod/dvfelctl" app-request
assert_grep 'mount -o bind .*libcodec2_aml_video_decoder\.so' "$E8/calls.log" "apply-video bind-mounts patched vdec lib"
assert_grep 'mount -o bind .*libvendor_c2componentstore\.so' "$E8/calls.log" "apply-video bind-mounts patched store lib"
assert_grep 'setprop ctl\.restart android-hardware-media-c2-hal-1-2' "$E8/calls.log" "apply-video restarts media c2 HAL"
assert_grep 'PATCHED_VDEC' "$E8/vendor_lib/libcodec2_aml_video_decoder.so" "active vdec target has patched payload"
assert_grep 'PATCHED_STORE' "$E8/vendor_lib/libvendor_c2componentstore.so" "active store target has patched payload"

# Idempotent second apply-video does NOT remount or restart services
: > "$E8/calls.log"
run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-video
if grep -qE '^(mount|umount|setprop ctl\.restart)' "$E8/calls.log"; then
  err "idempotent apply-video should not remount or restart media services"
else
  ok "idempotent apply-video is a no-op when already active"
fi

# During active FEL session, disabling defers media restart cleanly
printf 'fixes session 1\n' > "$E8/debug/stats"
: > "$E8/calls.log"
run_in_env "$E8" sh "$E8/mod/dvfelctl" set DV_P7=0
run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-video
assert_grep 'umount .*libcodec2_aml_video_decoder\.so' "$E8/calls.log" "disabling DV_P7 unmounts bind-mount"
assert_file "$E8/data/video_restart_pending" "media restart deferred while FEL session active"
if grep -q 'ctl\.restart' "$E8/calls.log"; then
  err "apply-video must not restart media while FEL session is active"
else
  ok "apply-video skips media restart during active FEL session"
fi

# post-fs-data.sh runs apply-video --boot (no ctl.restart) when VC1_HW=1, unless locked_out
: > "$E8/calls.log"
run_in_env "$E8" sh "$E8/mod/post-fs-data.sh"
if grep -q 'ctl\.restart' "$E8/calls.log"; then
  err "post-fs-data.sh (--boot) must not issue ctl.restart"
else
  ok "post-fs-data.sh patches and mounts without ctl.restart"
fi
printf 'panic_count=2\n' > "$E8/data/locked_out"
: > "$E8/calls.log"
run_in_env "$E8" sh "$E8/mod/post-fs-data.sh"
if grep -q 'video_patcher' "$E8/calls.log"; then
  err "post-fs-data.sh must skip when module is locked out"
else
  ok "post-fs-data.sh skips video mounts when locked out"
fi
rm -f "$E8/data/locked_out"

# Fail-closed when video_patcher fails & preserves already-active mount cleanly
ln -s "$E8/secret_dir" "$E8/data/patched" 2>/dev/null || true
printf '1\n' > "$E8/fail_video_patcher"
: > "$E8/calls.log"
run_in_env "$E8" sh "$E8/mod/dvfelctl" set DV_P7=1
if run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-video; then
  err "apply-video should fail closed when video_patcher errors"
else
  ok "apply-video fails closed when video_patcher fails"
fi
if grep -q '^umount ' "$E8/calls.log"; then
  err "apply-video must not unmount active VC-1 bind-mount on video_patcher error"
else
  ok "apply-video preserves existing bind-mount when video_patcher errors"
fi
printf '1\n' > "$E8/sys_aml/dnlp_en_dsw"
ST_PQ2=$(run_in_env "$E8" sh "$E8/mod/dvfelctl" status)
assert_eq "$(printf '%s\n' "$ST_PQ2" | grep '^pq_purist_active=')" "pq_purist_active=0" "pq_purist_active checks dnlp_en_dsw=0"
rm -f "$E8/fail_video_patcher"
run_in_env "$E8" sh "$E8/mod/dvfelctl" apply-video
if [ -L "$E8/data/patched" ]; then
  err "apply-video left symlink at DATA/patched"
else
  ok "apply-video replaces symlinked DATA/patched safely"
fi

# uninstall.sh restores AISR/sysfs from pq.saved and unmounts active bind-mounts
run_in_env "$E8" sh "$E8/mod/uninstall.sh"
assert_eq "$(cat "$E8/prop_aisr")" "true" "uninstall.sh restores persist.vendor.sys.aisr=true"
assert_no_file "$E8/data" "uninstall.sh removes DATA state after restore"
assert_grep 'STOCK_STORE' "$E8/vendor_lib/libvendor_c2componentstore.so" "uninstall.sh unmounted patched store lib"

# 9. Dynamic LTO suffix discovery, service.sh param passing, and multi-kernel ko/<uname -r>/dvfel.ko
E9=$(make_env lto_multikernel)
: > "$E9/sys_dvfel/lldv_hdr10"
# Populate fake .ko WITH drm_pkt_sym & vsif_pkt_sym modinfo strings inside ko/<rel>/dvfel.ko
REL_VER="5.15.196-android14-11-g3d26c188ef7e-ab14657224"
mkdir -p "$E9/mod/ko/$REL_VER"
printf 'ELF_KO\0parm=drm_pkt_sym:c\0parm=vsif_pkt_sym:c\0' > "$E9/mod/ko/$REL_VER/dvfel.ko"
run_in_env "$E9" sh "$E9/mod/service.sh"
assert_grep "insmod $E9/mod/ko/$REL_VER/dvfel\.ko open_driver_fixed=1 fel_composer_mode=1 drm_pkt_sym=hdmitx_set_drm_pkt\.17779c1af08c73f32d908178815cddfb vsif_pkt_sym=hdmitx_set_vsif_pkt\.17779c1af08c73f32d908178815cddfb" \
  "$E9/calls.log" "service.sh uses ko/<uname -r>/dvfel.ko and passes dynamic hdmitx21 LTO syms"

# Without parm=drm_pkt_sym in legacy .ko, service.sh omits new params for compatibility
E10=$(make_env lto_legacy_ko)
printf 'LEGACY_KO\n' > "$E10/mod/dvfel.ko"
run_in_env "$E10" sh "$E10/mod/service.sh"
if grep -q 'drm_pkt_sym=' "$E10/calls.log"; then
  err "service.sh must not pass drm_pkt_sym to legacy dvfel.ko without that module_param"
else
  ok "service.sh omits drm_pkt_sym on legacy dvfel.ko while preserving compatibility"
fi

# Bare unsuffixed fallback + ambiguous rejection in discover_hdmitx21_lto_syms
cat > "$E10/proc/kallsyms_bare" <<'EOF'
ffffffc001900100 t hdmitx_set_drm_pkt	[aml_media]
ffffffc001900200 t hdmitx_set_vsif_pkt	[aml_media]
EOF
BARE_RES=$(run_in_env "$E10" env MODDIR="$E10/mod" sh -c '. "$MODDIR/common/compat.sh"; discover_hdmitx21_lto_syms "$1" && echo "$HDMITX_DRM_SYM $HDMITX_VSIF_SYM"' sh "$E10/proc/kallsyms_bare")
assert_eq "$BARE_RES" "hdmitx_set_drm_pkt hdmitx_set_vsif_pkt" "discover_hdmitx21_lto_syms falls back to bare symbols"

cat > "$E10/proc/kallsyms_ambig" <<'EOF'
ffffffc001900000 t hdmitx21_foo.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa	[aml_media]
ffffffc001900100 t hdmitx_set_drm_pkt.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa	[aml_media]
ffffffc001900200 t hdmitx_set_vsif_pkt.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa	[aml_media]
ffffffc001901000 t hdmitx21_foo.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb	[aml_media]
ffffffc001901100 t hdmitx_set_drm_pkt.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb	[aml_media]
ffffffc001901200 t hdmitx_set_vsif_pkt.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb	[aml_media]
EOF
if run_in_env "$E10" env MODDIR="$E10/mod" sh -c '. "$MODDIR/common/compat.sh"; discover_hdmitx21_lto_syms "$1"' sh "$E10/proc/kallsyms_ambig" 2>/dev/null; then
  err "discover_hdmitx21_lto_syms must reject ambiguous multiple hdmitx21 hashes"
else
  ok "discover_hdmitx21_lto_syms rejects ambiguous multiple hdmitx21 pairs"
fi

# 10. magisk/build_module.sh multi-kernel DVFEL_KO_DIR packaging check
MULTI_KO=$(mktemp -d "$TMP/multi_ko.XXXXXX")
MULTI_ZIP="$TMP/multi_out.zip"
mkdir -p "$MULTI_KO/5.15.196-android14-testA" "$MULTI_KO/5.15.200-android14-testB"
printf 'KO_A\n' > "$MULTI_KO/5.15.196-android14-testA/dvfel.ko"
printf 'KO_B\n' > "$MULTI_KO/5.15.200-android14-testB/dvfel.ko"
if [ -f "$REPO/player/build/DvfelSettings.apk" ] && [ -f "$REPO/player/build/dvstock.dex" ]; then
  DVFEL_KO_DIR="$MULTI_KO" DVFEL_OUT="$MULTI_ZIP" bash "$REPO/magisk/build_module.sh" >/dev/null
  ZIP_LIST=$(python3 -I -c "import sys,zipfile; print('\n'.join(i.filename for i in zipfile.ZipFile(sys.argv[1]).infolist()))" "$MULTI_ZIP")
  if printf '%s\n' "$ZIP_LIST" | grep -qx 'ko/5.15.196-android14-testA/dvfel.ko' &&
     printf '%s\n' "$ZIP_LIST" | grep -qx 'ko/5.15.200-android14-testB/dvfel.ko'; then
    ok "build_module.sh bundles multi-kernel ko/<uname -r>/dvfel.ko entries cleanly"
  else
    err "build_module.sh missing expected ko/<uname -r>/dvfel.ko entries"
  fi
fi

printf 'TOTAL PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
