#!/usr/bin/env bash
# Mocked host tests for tools/verify_on_device.sh.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$REPO/tools/verify_on_device.sh"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
err() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1"; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/dvfel_verify_test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# Build mock adb that answers based on MOCK_CASE
cat > "$TMP/mock_adb" <<'EOF'
#!/usr/bin/env bash
set -eu
if [ "${1:-}" = "-s" ]; then shift 2; fi
[ "${1:-}" = "shell" ] || exit 2
cmd="$2"

if [[ "$cmd" == "echo ADB_OK" ]]; then
  echo "ADB_OK"; exit 0
fi
if [[ "$cmd" == *"su -c "* && "$cmd" == *"id -u"* ]]; then
  echo "0"; exit 0
fi
if [[ "$cmd" == *"ro.product.device"* ]]; then
  [ "${MOCK_CASE:-ok}" = "bad_dev" ] && echo "wrongbox" || echo "jarvis2"
  echo "5.15.196-android14-11-g3d26c188ef7e-ab14657224"
  echo "15640252"
  exit 0
fi
if [[ "$cmd" == *"/proc/modules"* && "$cmd" == *"mgr="* ]]; then
  echo "mgr=magisk"
  echo "aml_media 10326016 77 - Live 0x0"
  echo "dovi_s7d_5_15_stb26 589824 0 - Live 0x0"
  exit 0
fi
if [[ "$cmd" == *"hdmitx21_"* && "$cmd" == *"/proc/kallsyms"* ]]; then
  if [ "${MOCK_CASE:-ok}" = "missing_lto" ]; then
    exit 1
  fi
  echo "hdmitx_set_drm_pkt.17779c1af08c73f32d908178815cddfb hdmitx_set_vsif_pkt.17779c1af08c73f32d908178815cddfb"
  exit 0
fi
if [[ "$cmd" == *"/proc/kallsyms"* ]]; then
  if [ "${MOCK_CASE:-ok}" = "missing_sym" ]; then
    echo "commit_reg"
  fi
  exit 0
fi
if [[ "$cmd" == *"for p in"* ]]; then
  exit 0
fi
if [[ "$cmd" == *"for f in /vendor/lib"* ]]; then
  [ "${MOCK_CASE:-ok}" = "missing_vlib" ] && echo "missing:/vendor/lib/libvendor_c2componentstore.so"
  echo "pq aisr=true aipq=127 dnlp2=1"
  exit 0
fi
if [[ "$cmd" == *"ls -1 /data/adb/modules"* ]]; then
  echo "onn_lossless_passthrough"
  echo "onn_dvfel"
  exit 0
fi
if [[ "$cmd" == *"cat /sys/class/display/mode"* ]]; then
  echo "2160p60hz"
  echo "lldv_422=1"
  exit 0
fi
if [[ "$cmd" == *"dvfel "* && "$cmd" == *"/proc/modules"* ]]; then
  [ "${MOCK_CASE:-ok}" = "not_loaded" ] && echo "NOT_LOADED" || echo "LOADED"
  exit 0
fi
if [[ "$cmd" == *"ls -lZ /dev/dvfel"* ]]; then
  echo "crw-rw-rw- 1 root root u:object_r:dvfel_device:s0 /dev/dvfel"
  echo "-r--r--r-- 1 root root u:object_r:dvfel_sysfs:s0 /sys/module/dvfel/version"
  exit 0
fi
if [[ "$cmd" == *"wait_el=%s"* ]]; then
  echo "wait_el=Y seek=200"
  exit 0
fi
if [[ "$cmd" == *"debug.sf.early_gl_phase_offset_ns"* ]]; then
  echo "4000000"
  echo "20"
  echo "11"
  exit 0
fi
if [[ "$cmd" == *"insmod.pending"* ]]; then
  echo "pending=0"
  echo "locked=0"
  echo "panic=0"
  echo "loaded=1"
  echo "version=2026.12.04.1"
  echo "manager=magisk"
  echo "active=idle"
  echo "stock_dv=1"
  echo "monitor=1"
  exit 0
fi
if [[ "$cmd" == *"pm path org.dvfel.settings"* ]]; then
  echo "SYSTEM_ALERT_WINDOW: allow"
  exit 0
fi
if [[ "$cmd" == *"bin/video_patcher"* && "$cmd" == *"post-fs-data.sh"* ]]; then
  echo "pfs=1"
  echo "vp=1"
  if [ "${MOCK_CASE:-ok}" = "vc1_mismatch" ]; then
    echo "chk_dvp7=stock"
    echo "chk_vc1=patched"
    echo "mc_dvp7=0"
    echo "mc_vc1=0"
  elif [ "${MOCK_CASE:-ok}" = "dvp7_mismatch" ]; then
    echo "chk_dvp7=patched"
    echo "chk_vc1=stock"
    echo "mc_dvp7=0"
    echo "mc_vc1=0"
  else
    echo "chk_dvp7=stock"
    echo "chk_vc1=stock"
    echo "mc_dvp7=0"
    echo "mc_vc1=0"
  fi
  exit 0
fi
if [[ "$cmd" == *"dmesg"* ]]; then
  exit 0
fi
if [[ "$cmd" == *"lldv_setup.sh check"* ]]; then
  [ "${MOCK_CASE:-ok}" = "lldv_unsupported" ] && { echo "UNSUPPORTED: display does not accept 422,12bit"; exit 20; }
  echo "SUPPORTED: 422,12bit at 2160p60hz"
  exit 0
fi
if [[ "$cmd" == *"dvfelctl stockdv"* ]]; then
  echo "dv_enable=1"
  exit 0
fi
if [[ "$cmd" == *"dvfel_ioctl_test"* && "$cmd" == *"HAS_IOCTL_TEST"* ]]; then
  echo "NO_IOCTL_TEST"
  exit 0
fi
echo "UNHANDLED: $cmd" >&2
exit 1
EOF
chmod +x "$TMP/mock_adb"

# Test help
if "$SCRIPT" --help >/dev/null; then ok "verify_on_device --help works"; else err "help failed"; fi

# Test all pass
if ADB="$TMP/mock_adb" "$SCRIPT" -s 10.0.0.1:5555 all >/dev/null; then
  ok "verify_on_device all passes on valid mock"
else
  err "verify_on_device all failed on valid mock"
fi

# Test recovery pass and warn
if ADB="$TMP/mock_adb" "$SCRIPT" recovery >/dev/null; then
  ok "verify_on_device recovery passes on valid mock"
else
  err "verify_on_device recovery failed on valid mock"
fi
REC_WARN=$(ADB="$TMP/mock_adb" MOCK_CASE=lldv_unsupported "$SCRIPT" recovery)
if printf '%s\n' "$REC_WARN" | grep -q '\[WARN\].*display unsupported'; then
  ok "verify_on_device recovery warns (not fails) on unsupported display"
else
  err "verify_on_device recovery should warn on rc=20"
fi

# Test failure cases
for mc in bad_dev missing_sym missing_lto missing_vlib; do
  if ADB="$TMP/mock_adb" MOCK_CASE="$mc" "$SCRIPT" preflight >/dev/null 2>&1; then
    err "preflight should fail on MOCK_CASE=$mc"
  else
    ok "preflight fails cleanly on MOCK_CASE=$mc"
  fi
done

for mc in not_loaded vc1_mismatch dvp7_mismatch; do
  if ADB="$TMP/mock_adb" MOCK_CASE="$mc" "$SCRIPT" postflash >/dev/null 2>&1; then
    err "postflash should fail on MOCK_CASE=$mc"
  else
    ok "postflash fails cleanly on MOCK_CASE=$mc"
  fi
done

# Regression check: verify dumpsys dvhe 128/ parser does not early-exit on header line
DUMPSYS_SNIP='  Decoder "c2.amlogic.dolby-vision.dvhe.decoder" supports
    profile/levels: [
         16/  256 (??/??),
         32/  256 (??/??),
        128/  256 (??/??),
        256/  256 (??/??) ]
  Decoder "c2.amlogic.dolby-vision.dvhe.decoder.secure" supports'
if printf '%s\n' "$DUMPSYS_SNIP" | awk '/Decoder "c2\.amlogic\.dolby-vision\.dvhe\.decoder"/{f=1; next} f && /128\//{ok=1; exit 0} f && /Decoder /{exit 1} END{exit !ok}'; then
  ok "dumpsys dvhe 128/ awk parser matches profile 7 cleanly"
else
  err "dumpsys dvhe 128/ awk parser failed to match 128/"
fi

printf 'TOTAL PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
