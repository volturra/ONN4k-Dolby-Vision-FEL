#!/bin/sh
# On-device ADB verification helper for onn 4K Pro Dolby Vision FEL.
#
# Commands:
#   preflight   Read-only pre-flash compatibility, kallsyms, sysfs, and coexistence checks
#   postflash   Read-only post-flash/post-reboot verification (dvfel.ko, SELinux, props, monitor, dmesg)
#   recovery    Read-only LLDV capability, stockdv API, and module control verification
#   all         Run preflight + postflash
set -eu
LC_ALL=C
export LC_ALL

case "$0" in */*) _d=${0%/*} ;; *) _d=. ;; esac
SCRIPT_DIR=$(CDPATH='' cd -- "${_d:-/}" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
CONSTANTS_FILE="$REPO_ROOT/magisk/onn_dvfel/common/constants.sh"

if [ ! -f "$CONSTANTS_FILE" ]; then
  echo "ERROR: missing $CONSTANTS_FILE (run from repo checkout)" >&2
  exit 1
fi
. "$CONSTANTS_FILE"

ADB="${ADB:-adb}"
ADB_SERIAL="${ONN_BOX:-}"
CMD=""

MOD_PATH="/data/adb/modules/$MOD_ID"
STATE_DIR="$DEFAULT_DATA_DIR"

PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0
SKIP_COUNT=0
ADB_OUT=""
ROOT_READY=0

usage() {
  cat <<EOF
Usage: $0 [-s <serial>] <preflight|postflash|recovery|all>

Options:
  -s, --serial <serial>   Target ADB device serial (default: \$ONN_BOX or sole adb device)
  -h, --help              Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
  -s | --serial)
    if [ $# -lt 2 ] || [ -z "$2" ]; then usage >&2; exit 2; fi
    ADB_SERIAL="$2"
    shift 2
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "ERROR: unknown option: $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    if [ -n "$CMD" ]; then
      echo "ERROR: unexpected argument: $1" >&2
      usage >&2
      exit 2
    fi
    CMD="$1"
    shift
    ;;
  esac
done

case "$CMD" in
preflight | postflash | recovery | all) ;;
*)
  usage >&2
  exit 2
  ;;
esac

pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf '[FAIL] %s\n' "$1"; }
warn() { WARN_COUNT=$((WARN_COUNT + 1)); printf '[WARN] %s\n' "$1"; }
skip() { SKIP_COUNT=$((SKIP_COUNT + 1)); printf '[SKIP] %s\n' "$1"; }

adb_run() {
  if [ -n "$ADB_SERIAL" ]; then
    "$ADB" -s "$ADB_SERIAL" "$@"
  else
    "$ADB" "$@"
  fi
}

adb_shell() {
  local rc=0
  ADB_OUT=$(adb_run shell "$1" 2>&1) || rc=$?
  ADB_OUT=$(printf '%s\n' "$ADB_OUT" | tr -d '\r')
  return "$rc"
}

adb_root_shell() {
  local script="$1" escaped="" rc=0
  escaped=$(printf '%s' "$script" | sed "s/'/'\\\\''/g")
  ADB_OUT=$(adb_run shell "su -c '$escaped'" 2>&1) || rc=$?
  ADB_OUT=$(printf '%s\n' "$ADB_OUT" | tr -d '\r')
  return "$rc"
}

word_in_list() {
  local needle="$1" list="$2" item
  [ -n "$needle" ] || return 1
  for item in $list; do
    if [ "$item" = "$needle" ]; then
      return 0
    fi
  done
  return 1
}

check_connectivity_and_root() {
  local uid_out=""
  if ! adb_shell "echo ADB_OK" || ! printf '%s\n' "$ADB_OUT" | grep -q '^ADB_OK$'; then
    fail "adb connectivity failed (${ADB_OUT:-no output})"
    return 1
  fi
  pass "adb device reachable${ADB_SERIAL:+ ($ADB_SERIAL)}"

  if adb_root_shell "id -u" && [ "$(printf '%s\n' "$ADB_OUT" | tail -n 1)" = "0" ]; then
    ROOT_READY=1
    pass "root shell available (uid=0)"
  else
    ROOT_READY=0
    fail "root shell (su -c) unavailable: $ADB_OUT"
    return 1
  fi
  return 0
}

run_preflight() {
  printf '=== Preflight Verification ===\n'
  local dev rel fw syms_csv missing_syms="" missing_nodes=""

  adb_shell "getprop ro.product.device; uname -r; getprop ro.build.version.incremental" || {
    fail "failed to read device properties"
    return 1
  }
  dev=$(printf '%s\n' "$ADB_OUT" | sed -n '1p')
  rel=$(printf '%s\n' "$ADB_OUT" | sed -n '2p')
  fw=$(printf '%s\n' "$ADB_OUT" | sed -n '3p')

  if word_in_list "$dev" "$SUPPORTED_DEVICES"; then
    pass "device matches supported target: $dev"
  else
    fail "unsupported device '$dev' (expected: $SUPPORTED_DEVICES)"
  fi

  if word_in_list "$rel" "$SUPPORTED_KERNELS"; then
    pass "kernel matches supported vermagic: $rel"
  else
    fail "unsupported kernel '$rel'"
  fi

  if word_in_list "$fw" "$SUPPORTED_FWS"; then
    pass "firmware build supported: $fw"
  else
    fail "unsupported firmware '$fw' (expected: $SUPPORTED_FWS)"
  fi

  if adb_root_shell '
    if [ -x /data/adb/ksu/bin/ksud ]; then echo "mgr=kernelsu"
    elif [ -x /data/adb/ap/bin/apd ]; then echo "mgr=apatch"
    elif command -v magisk >/dev/null 2>&1 || [ -x /data/adb/magisk/magisk ]; then echo "mgr=magisk"
    else echo "mgr=unknown"
    fi
    grep -E "^(aml_media|dovi_s7d_5_15_stb26) " /proc/modules || true
  '; then
    case "$ADB_OUT" in
    *mgr=unknown*) warn "root manager not recognized" ;;
    *) pass "root manager detected: $(printf '%s\n' "$ADB_OUT" | sed -n 's/^mgr=//p' | head -n 1)" ;;
    esac
    if printf '%s\n' "$ADB_OUT" | grep -q '^aml_media '; then
      pass "aml_media kernel module loaded"
    else
      fail "aml_media kernel module not loaded"
    fi
    if printf '%s\n' "$ADB_OUT" | grep -q '^dovi_s7d_5_15_stb26 '; then
      pass "dovi_s7d_5_15_stb26 kernel module loaded"
    else
      fail "dovi_s7d_5_15_stb26 kernel module not loaded"
    fi
  else
    fail "failed to inspect loaded modules"
  fi

  syms_csv=$(printf '%s\n' $REQUIRED_KERNEL_SYMBOLS | tr '\n' ' ')
  if adb_root_shell "awk 'BEGIN { n=split(\"$syms_csv\", a, \" \"); for (i=1; i<=n; i++) if (a[i]!=\"\") want[a[i]]=1 } (\$3 in want) { seen[\$3]=1 } END { for (k in want) if (!(k in seen)) print k }' /proc/kallsyms"; then
    missing_syms=$(printf '%s\n' "$ADB_OUT" | sed '/^[[:space:]]*$/d' | tr '\n' ' ')
    if [ -z "$missing_syms" ]; then
      pass "all required kernel symbols present in /proc/kallsyms"
    else
      fail "missing kernel symbols in /proc/kallsyms: $missing_syms"
    fi
  else
    fail "failed to query /proc/kallsyms: $ADB_OUT"
  fi

  if adb_root_shell "awk '
    (\$2 == \"t\" || \$2 == \"T\") {
      s = \$3
      if (s ~ /\\.cfi_jt\$/ || s ~ /\\.(db|DRM_DB)\$/) next
      if (s ~ /^hdmitx21_.*\\.[0-9a-f]{32}\$/) { n = split(s, p, \".\"); has21[p[n]] = 1 }
      else if (s ~ /^hdmitx_set_drm_pkt\\.[0-9a-f]{32}\$/) { n = split(s, p, \".\"); drm[p[n]] = s }
      else if (s ~ /^hdmitx_set_vsif_pkt\\.[0-9a-f]{32}\$/) { n = split(s, p, \".\"); vsif[p[n]] = s }
      else if (s == \"hdmitx_set_drm_pkt\") { bare_drm = s }
      else if (s == \"hdmitx_set_vsif_pkt\") { bare_vsif = s }
    }
    END {
      cnt = 0; out = \"\"
      for (sfx in has21) if ((sfx in drm) && (sfx in vsif)) { out = drm[sfx] \" \" vsif[sfx]; cnt++ }
      if (cnt == 1) { print out; exit 0 }
      if (cnt == 0 && bare_drm != \"\" && bare_vsif != \"\") { print bare_drm \" \" bare_vsif; exit 0 }
      exit 1
    }' /proc/kallsyms"; then
    pass "hdmitx21 LTO pair uniquely discovered: $(printf '%s\n' "$ADB_OUT" | tail -n 1)"
  else
    fail "hdmitx21 LTO drm/vsif symbol pair missing or ambiguous in /proc/kallsyms"
  fi

  if adb_root_shell "for p in $DEFAULT_AML_PARAMS/dolby_vision_enable $DEFAULT_AML_PARAMS/dolby_vision_policy $DEFAULT_AML_PARAMS/dolby_vision_mode $DEFAULT_AML_PARAMS/dolby_vision_ll_policy $DEFAULT_AML_PARAMS/dv_ll_output_mode $DEFAULT_AML_PARAMS/force_vsvdb $DEFAULT_AML_PARAMS/vsvdb_data $DEFAULT_AML_PARAMS/dolby_vision_status $DEFAULT_DV_MODE $DEFAULT_HDMITX/dc_cap $DEFAULT_HDMITX/hdr_cap $DEFAULT_HDMITX/dv_cap $DEFAULT_HDMITX/disp_cap $DEFAULT_HDMITX/hdmitx_basic_config $DEFAULT_HDMITX/edid $DEFAULT_HDMITX/rawedid $DEFAULT_DISPLAY_MODE $DEFAULT_DROIDLOGIC_JAR; do [ -e \"\$p\" ] || echo \"\$p\"; done"; then
    missing_nodes=$(printf '%s\n' "$ADB_OUT" | sed '/^[[:space:]]*$/d' | tr '\n' ' ')
    if [ -z "$missing_nodes" ]; then
      pass "all required sysfs nodes and framework jar present"
    else
      fail "missing sysfs/framework paths: $missing_nodes"
    fi
  else
    fail "failed to check sysfs paths"
  fi

  if adb_root_shell "ls -1 /data/adb/modules 2>/dev/null || true"; then
    pass "coexistence scan ok (modules: $(printf '%s\n' "$ADB_OUT" | tr '\n' ' '))"
  fi

  if adb_root_shell "cat $DEFAULT_DISPLAY_MODE 2>/dev/null; grep -qx 422,12bit $DEFAULT_HDMITX/dc_cap 2>/dev/null && echo lldv_422=1 || echo lldv_422=0; cat $DEFAULT_HDMITX/dv_cap 2>/dev/null | head -n 3"; then
    pass "display state queried ($(printf '%s\n' "$ADB_OUT" | head -n 2 | tr '\n' ' '))"
  else
    warn "could not read display capabilities"
  fi

  if adb_root_shell "for f in $DEFAULT_VENDOR_LIB_DIR/$DEFAULT_C2_VDEC_SO $DEFAULT_VENDOR_LIB_DIR/$DEFAULT_C2_STORE_SO; do [ -f \"\$f\" ] || echo \"missing:\$f\"; done; aisr=\$(getprop $DEFAULT_AISR_PROP 2>/dev/null || true); aipq=\$(cat $DEFAULT_AML_PARAMS/aipq_en 2>/dev/null || true); dnlp2=\$(cat $DEFAULT_AML_PARAMS/dnlp_en_2 2>/dev/null || true); echo \"pq aisr=\$aisr aipq=\$aipq dnlp2=\$dnlp2\""; then
    local missing_libs
    missing_libs=$(printf '%s\n' "$ADB_OUT" | grep '^missing:' | tr '\n' ' ' || true)
    if [ -z "$missing_libs" ]; then
      pass "vendor video C2 libs and PQ sysfs present ($(printf '%s\n' "$ADB_OUT" | grep '^pq ' | head -n 1))"
    else
      fail "missing vendor video libs: $missing_libs"
    fi
  else
    fail "failed checking vendor video libs / PQ sysfs"
  fi
}

run_postflash() {
  printf '=== Post-Flash Verification ===\n'
  local st_line ctx

  if adb_root_shell "grep -q '^dvfel ' /proc/modules && echo LOADED || echo NOT_LOADED"; then
    if printf '%s\n' "$ADB_OUT" | grep -q '^LOADED$'; then
      pass "dvfel kernel module is loaded"
    else
      fail "dvfel kernel module is not loaded"
    fi
  else
    fail "failed to read /proc/modules"
  fi

  if adb_root_shell "ls -lZ $DEFAULT_DEV_DVFEL $DEFAULT_DVFEL_VERSION_FILE 2>&1"; then
    if printf '%s\n' "$ADB_OUT" | grep -q "crw-rw-rw-" && printf '%s\n' "$ADB_OUT" | grep -q "dvfel_device"; then
      pass "$DEFAULT_DEV_DVFEL has mode 0666 and dvfel_device context"
    else
      fail "$DEFAULT_DEV_DVFEL permissions or SELinux label unexpected: $ADB_OUT"
    fi
    if printf '%s\n' "$ADB_OUT" | grep -q "dvfel_sysfs"; then
      pass "$DEFAULT_DVFEL_VERSION_FILE has dvfel_sysfs context"
    else
      fail "$DEFAULT_DVFEL_VERSION_FILE SELinux label unexpected: $ADB_OUT"
    fi
  else
    fail "$DEFAULT_DEV_DVFEL or $DEFAULT_DVFEL_VERSION_FILE missing"
  fi

  if adb_root_shell "printf 'wait_el=%s seek=%s\n' \"\$(cat $DEFAULT_DVFEL_PARAMS/wait_el 2>/dev/null)\" \"\$(cat $DEFAULT_DVFEL_PARAMS/seek_wait_ms 2>/dev/null)\""; then
    case "$ADB_OUT" in
    *"wait_el=Y seek=200"* | *"wait_el=1 seek=200"*)
      pass "dvfel module parameters set ($ADB_OUT)" ;;
    *)
      fail "unexpected dvfel module parameters: $ADB_OUT" ;;
    esac
  else
    fail "failed reading dvfel module parameters"
  fi

  if adb_root_shell "getprop debug.sf.early_gl_phase_offset_ns; getprop vendor.media.c2.vdec.margin; getprop debug.dvfp.sc2_buffers"; then
    local sf_off margin sc2
    sf_off=$(printf '%s\n' "$ADB_OUT" | sed -n '1p')
    margin=$(printf '%s\n' "$ADB_OUT" | sed -n '2p')
    sc2=$(printf '%s\n' "$ADB_OUT" | sed -n '3p')
    case "$sf_off" in
    "" | *[!0-9]*) sf_off=0 ;;
    esac
    if [ "$sf_off" -ge 4000000 ] && [ "$margin" = "20" ] && [ "$sc2" = "11" ]; then
      pass "system.prop values active (sf=${sf_off}, margin=${margin}, sc2=${sc2})"
    else
      fail "system.prop mismatch (sf=${sf_off:-unset}, margin=${margin:-unset}, sc2=${sc2:-unset})"
    fi
  else
    fail "failed to read system.prop properties"
  fi

  if adb_root_shell "
    [ -e $STATE_DIR/insmod.pending ] && echo pending=1 || echo pending=0
    [ -e $STATE_DIR/locked_out ] && echo locked=1 || echo locked=0
    printf 'panic=%s\n' \"\$(cat $STATE_DIR/panic_count 2>/dev/null || echo 0)\"
    sh $MOD_PATH/dvfelctl status
    ps -ef 2>/dev/null | grep -E 'dvfelctl.*monitor' >/dev/null && echo monitor=1 || echo monitor=0
  "; then
    if printf '%s\n' "$ADB_OUT" | grep -q '^pending=0$' && printf '%s\n' "$ADB_OUT" | grep -q '^locked=0$'; then
      if printf '%s\n' "$ADB_OUT" | grep -q '^panic=0$'; then
        pass "panic guard clean (pending=0, locked=0, panic=0)"
      else
        warn "panic guard active fallback ($(printf '%s\n' "$ADB_OUT" | grep '^panic=' | head -n 1))"
      fi
    else
      fail "panic guard not clean: $(printf '%s\n' "$ADB_OUT" | grep -E '^(pending|locked|panic)=')"
    fi
    if printf '%s\n' "$ADB_OUT" | grep -q '^loaded=1$' && printf '%s\n' "$ADB_OUT" | grep -q '^monitor=1$'; then
      st_line=$(printf '%s\n' "$ADB_OUT" | grep -E '^(version|manager|active|stock_dv)=' | tr '\n' ' ')
      pass "dvfelctl status + monitor healthy ($st_line)"
    else
      fail "dvfelctl status or monitor unhealthy"
    fi
  else
    fail "failed running dvfelctl status / guard checks"
  fi

  if adb_root_shell "pm path $DEFAULT_APP_PKG >/dev/null 2>&1 && appops get $DEFAULT_APP_PKG SYSTEM_ALERT_WINDOW 2>&1"; then
    if printf '%s\n' "$ADB_OUT" | grep -qi 'allow'; then
      pass "$DEFAULT_APP_PKG installed with SYSTEM_ALERT_WINDOW allow"
    else
      warn "$DEFAULT_APP_PKG overlay appops not allow: $ADB_OUT"
    fi
  else
    warn "$DEFAULT_APP_PKG not installed or overlay query failed"
  fi

  if adb_root_shell "
    [ -x $MOD_PATH/post-fs-data.sh ] && echo pfs=1 || echo pfs=0
    [ -x $MOD_PATH/bin/video_patcher ] && echo vp=1 || echo vp=0
    if [ -x $MOD_PATH/bin/video_patcher ]; then
      echo \"chk_dvp7=\$($MOD_PATH/bin/video_patcher check-dvp7 $DEFAULT_VENDOR_LIB_DIR/$DEFAULT_C2_VDEC_SO 2>/dev/null || echo err)\"
      echo \"chk_vc1=\$($MOD_PATH/bin/video_patcher check-vc1 $DEFAULT_VENDOR_LIB_DIR/$DEFAULT_C2_STORE_SO 2>/dev/null || echo err)\"
    fi
    dumpsys media.player 2>/dev/null | awk '/Decoder \"c2\\.amlogic\\.dolby-vision\\.dvhe\\.decoder\"/{f=1; next} f && /128\\//{ok=1; exit 0} f && /Decoder /{exit 1} END{exit !ok}' && echo mc_dvp7=1 || echo mc_dvp7=0
    dumpsys media.player 2>/dev/null | grep -q 'c2\.amlogic\.vc1\.decoder\"' && echo mc_vc1=1 || echo mc_vc1=0
  "; then
    if printf '%s\n' "$ADB_OUT" | grep -q '^pfs=1$' && printf '%s\n' "$ADB_OUT" | grep -q '^vp=1$'; then
      local chk_dvp7 chk_vc1 mc_dvp7 mc_vc1
      chk_dvp7=$(printf '%s\n' "$ADB_OUT" | sed -n 's/^chk_dvp7=//p' | head -n 1)
      chk_vc1=$(printf '%s\n' "$ADB_OUT" | sed -n 's/^chk_vc1=//p' | head -n 1)
      mc_dvp7=$(printf '%s\n' "$ADB_OUT" | sed -n 's/^mc_dvp7=//p' | head -n 1)
      mc_vc1=$(printf '%s\n' "$ADB_OUT" | sed -n 's/^mc_vc1=//p' | head -n 1)
      if { [ "$chk_dvp7" = "stock" ] || [ "$chk_dvp7" = "patched" ]; } && { [ "$chk_vc1" = "stock" ] || [ "$chk_vc1" = "patched" ]; }; then
        pass "video_patcher operational (dvp7=$chk_dvp7 vc1=$chk_vc1 mc_dvp7=$mc_dvp7 mc_vc1=$mc_vc1)"
      else
        fail "video_patcher check failed (dvp7=${chk_dvp7:-unset} vc1=${chk_vc1:-unset})"
      fi
      if [ "$chk_dvp7" = "patched" ] && [ "$mc_dvp7" != "1" ]; then
        fail "DV Profile 7 patched on disk but absent from dumpsys media.player"
      fi
      if [ "$chk_vc1" = "patched" ] && [ "$mc_vc1" != "1" ]; then
        fail "HW VC-1 patched on disk but absent from dumpsys media.player"
      fi
    else
      fail "missing executable post-fs-data.sh or bin/video_patcher ($ADB_OUT)"
    fi
  else
    fail "failed verifying video_patcher / post-fs-data state"
  fi

  if adb_root_shell "dmesg 2>/dev/null | grep -iE 'dvfel.*(fail|refused|error|oops|bug|panic)|cfi.*fail' | tail -n 10 || true"; then
    if [ -z "$(printf '%s\n' "$ADB_OUT" | sed '/^[[:space:]]*$/d')" ]; then
      pass "dmesg clean of dvfel/CFI errors"
    else
      warn "dmesg contains warnings/errors: $ADB_OUT"
    fi
  fi
}

run_recovery() {
  printf '=== Recovery & Health Check ===\n'
  local lldv_rc=0

  if adb_root_shell "sh $MOD_PATH/lldv_setup.sh check"; then
    pass "lldv_setup.sh check: display supports LLDV ($ADB_OUT)"
  else
    lldv_rc=$?
    if [ "$lldv_rc" -eq 12 ] || [ "$lldv_rc" -eq 20 ] || [ "$lldv_rc" -eq 21 ] || [ "$lldv_rc" -eq 14 ]; then
      warn "lldv_setup.sh check reported display unsupported/asleep (rc=$lldv_rc): $ADB_OUT"
    else
      fail "lldv_setup.sh check failed unexpectedly (rc=$lldv_rc): $ADB_OUT"
    fi
  fi

  if adb_root_shell "sh $MOD_PATH/dvfelctl stockdv"; then
    pass "dvfelctl stockdv read succeeded ($(printf '%s\n' "$ADB_OUT" | tr '\n' ' '))"
  else
    fail "dvfelctl stockdv read failed: $ADB_OUT"
  fi

  if adb_root_shell "[ -x /data/local/tmp/dvfel_ioctl_test ] && echo HAS_IOCTL_TEST || echo NO_IOCTL_TEST"; then
    if printf '%s\n' "$ADB_OUT" | grep -q '^HAS_IOCTL_TEST$'; then
      if adb_root_shell "sh $MOD_PATH/dvfelctl status | grep -q '^fel=0$' && /data/local/tmp/dvfel_ioctl_test || echo SKIP_FEL_ACTIVE"; then
        if printf '%s\n' "$ADB_OUT" | grep -q 'failures=0'; then
          pass "dvfel_ioctl_test passed ($ADB_OUT)"
        elif printf '%s\n' "$ADB_OUT" | grep -q '^SKIP_FEL_ACTIVE$'; then
          skip "dvfel_ioctl_test skipped while FEL session active"
        else
          fail "dvfel_ioctl_test failed: $ADB_OUT"
        fi
      else
        fail "dvfel_ioctl_test execution failed: $ADB_OUT"
      fi
    else
      skip "/data/local/tmp/dvfel_ioctl_test not staged on device"
    fi
  fi
}

if ! check_connectivity_and_root; then
  printf 'SUMMARY: PASS=%d FAIL=%d WARN=%d SKIP=%d\n' "$PASS_COUNT" "$FAIL_COUNT" "$WARN_COUNT" "$SKIP_COUNT"
  exit 1
fi

case "$CMD" in
preflight) run_preflight ;;
postflash) run_postflash ;;
recovery) run_recovery ;;
all) run_preflight; run_postflash ;;
esac

printf 'SUMMARY: PASS=%d FAIL=%d WARN=%d SKIP=%d\n' "$PASS_COUNT" "$FAIL_COUNT" "$WARN_COUNT" "$SKIP_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
