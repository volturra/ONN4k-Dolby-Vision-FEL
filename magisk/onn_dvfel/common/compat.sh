# Shared runtime helpers for customize.sh, service.sh, dvfelctl, and lldv_setup.sh.
# POSIX /system/bin/sh (mksh) compatible; no bashisms.

_COMPAT_BASE=${MODDIR:-${MODPATH:-}}
if [ -z "$_COMPAT_BASE" ]; then
	printf '%s\n' "compat.sh: MODDIR or MODPATH must be set" >&2
	return 1 2>/dev/null || exit 1
fi
. "$_COMPAT_BASE/common/constants.sh"

_read_current_uid() {
	if [ -x /system/bin/id ]; then
		/system/bin/id -u 2>/dev/null || echo 0
	elif [ -x /usr/bin/id ]; then
		/usr/bin/id -u 2>/dev/null || echo 0
	else
		sed -n 's/^Uid:[[:space:]]*[0-9]*[[:space:]]*\([0-9]*\).*/\1/p' /proc/self/status 2>/dev/null | head -n 1
	fi
}

_is_trusted_magisk_dir() {
	local raw="$1" canon=""
	case "$raw" in
	"" | *..* | *:* | *[[:space:]]*) return 1 ;;
	esac
	if [ -x /system/bin/readlink ]; then
		canon=$(/system/bin/readlink -f -- "$raw" 2>/dev/null || true)
	else
		canon=$(readlink -f -- "$raw" 2>/dev/null || true)
	fi
	case "$canon" in
	/debug_ramdisk | /sbin) ;;
	/dev/*/*) return 1 ;;
	/dev/[!/.]*) ;;
	*) return 1 ;;
	esac
	[ -d "$canon" ] || return 1
	if [ -f "$canon/magisk" ] && [ -x "$canon/magisk" ]; then
		printf '%s\n' "$canon"
		return 0
	fi
	if [ -f "$canon/magiskpolicy" ] && [ -x "$canon/magiskpolicy" ]; then
		printf '%s\n' "$canon"
		return 0
	fi
	return 1
}

_detect_magisk_tmp() {
	local cand="" mbin path_magisk=""
	for mbin in /debug_ramdisk/magisk /sbin/magisk /system/bin/magisk /system_ext/bin/magisk; do
		if [ -f "$mbin" ] && [ -x "$mbin" ]; then
			cand=$("$mbin" --path 2>/dev/null || true)
			if _is_trusted_magisk_dir "$cand"; then
				return 0
			fi
		fi
	done
	path_magisk=$(command -v magisk 2>/dev/null || true)
	case "$path_magisk" in
	/debug_ramdisk/magisk | /sbin/magisk | /dev/[!/.]*/magisk)
		case "$path_magisk" in
		/dev/*/*/magisk) ;;
		*)
			if [ -f "$path_magisk" ] && [ -x "$path_magisk" ]; then
				cand=$("$path_magisk" --path 2>/dev/null || true)
				if _is_trusted_magisk_dir "$cand"; then
					return 0
				fi
			fi
			;;
		esac
		;;
	esac
	return 1
}

_ONN_UID=$(_read_current_uid)
_ONN_TEST_MODE=0
_MAGISK_TMP=""
_ONN_INSTALLER_MODE_SAVED=${_ONN_INSTALLER_MODE:-0}
unset _ONN_INSTALLER_MODE

case "$_ONN_UID" in
"" | 0 | *[!0-9]*) _ONN_IS_NONROOT=0 ;;
*) _ONN_IS_NONROOT=1 ;;
esac

# Allow path/timing overrides ONLY in non-root host unit tests.
if [ "$_ONN_IS_NONROOT" = "1" ] && [ "${ONN_DVFEL_TEST_MODE:-0}" = "1" ]; then
	_ONN_TEST_MODE=1
else
	_MAGISK_TMP=$(_detect_magisk_tmp || true)
	if [ "$_ONN_INSTALLER_MODE_SAVED" != "1" ]; then
		PATH="${_MAGISK_TMP:+$_MAGISK_TMP:}/system/bin:/system_ext/bin:/vendor/bin:/sbin:/debug_ramdisk:/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk"
		export PATH
		umask 022
	fi
fi

cfg_val() {
	if [ "$_ONN_TEST_MODE" = "1" ] && [ -n "${2:-}" ]; then
		printf '%s\n' "$2"
	else
		printf '%s\n' "$1"
	fi
}

SYS_BIN=$(cfg_val "$DEFAULT_SYS_BIN" "${SYS_BIN:-}")
PROC_ROOT=$(cfg_val "$DEFAULT_PROC_ROOT" "${PROC_ROOT:-}")
SYS_ROOT=$(cfg_val "$DEFAULT_SYS_ROOT" "${SYS_ROOT:-}")
ADB_ROOT=$(cfg_val "$DEFAULT_ADB_ROOT" "${ADB_ROOT:-}")
DATA=$(cfg_val "$ADB_ROOT/$STATE_SUBDIR" "${DATA:-}")
APP=$(cfg_val "$DEFAULT_APP_PKG" "${APP:-}")
APPDIR=$(cfg_val "$DEFAULT_APPDIR" "${APPDIR:-}")

P=$(cfg_val "$DEFAULT_AML_PARAMS" "${AML_PARAMS_DIR:-}")
H=$(cfg_val "$DEFAULT_HDMITX" "${HDMITX_DIR:-}")
M=$(cfg_val "$DEFAULT_DVFEL_PARAMS" "${DVFEL_PARAMS_DIR:-}")
DISPLAY_MODE_FILE=$(cfg_val "$DEFAULT_DISPLAY_MODE" "${DISPLAY_MODE_FILE:-}")
DV_MODE_FILE=$(cfg_val "$DEFAULT_DV_MODE" "${DV_MODE_FILE:-}")
DEBUG_DIR=$(cfg_val "$DEFAULT_DEBUG_DIR" "${DEBUG_DIR:-}")
DEV_DVFEL=$(cfg_val "$DEFAULT_DEV_DVFEL" "${DEV_DVFEL:-}")
DVFEL_VERSION_FILE=$(cfg_val "$DEFAULT_DVFEL_VERSION_FILE" "${DVFEL_VERSION_FILE:-}")
MODULES_FILE=$(cfg_val "$DEFAULT_MODULES_FILE" "${MODULES_FILE:-}")
BOOT_ID_FILE=$(cfg_val "$DEFAULT_BOOT_ID_FILE" "${BOOT_ID_FILE:-}")
ENV_BLOCK=$(cfg_val "$DEFAULT_ENV_BLOCK" "${ENV_BLOCK:-}")
DROIDLOGIC_JAR=$(cfg_val "$DEFAULT_DROIDLOGIC_JAR" "${DROIDLOGIC_JAR:-}")
VENDOR_LIB_DIR=$(cfg_val "$DEFAULT_VENDOR_LIB_DIR" "${VENDOR_LIB_DIR:-}")
C2_VDEC_LIB="$VENDOR_LIB_DIR/$DEFAULT_C2_VDEC_SO"
C2_STORE_LIB="$VENDOR_LIB_DIR/$DEFAULT_C2_STORE_SO"
MOUNTINFO_FILE=$(cfg_val "$DEFAULT_MOUNTINFO_FILE" "${MOUNTINFO_FILE:-}")
KALLSYMS_FILE=$(cfg_val "$DEFAULT_KALLSYMS_FILE" "${KALLSYMS_FILE:-}")
AISR_PROP=$(cfg_val "$DEFAULT_AISR_PROP" "${AISR_PROP:-}")

PANIC_PENDING="$DATA/insmod.pending"
PANIC_COUNT_FILE="$DATA/panic_count"
LOCKED_OUT_FILE="$DATA/locked_out"
GOOD_KO_FILE="$DATA/dvfel-good.ko"
GOOD_REL_FILE="$DATA/dvfel-good.rel"
PATCHED_DIR="$DATA/patched"
PQ_SAVED_FILE="$DATA/pq.saved"
PANIC_RECOVERY_KO=""
_CR=$(printf '\r')

# Ordered root-manager tool lookup.
find_manager_tool() {
	local tool="$1" dir
	if [ -n "${KSU:-}" ] || [ -n "${KSU_VER_CODE:-}" ]; then
		set -- "$ADB_ROOT/ksu/bin" "$ADB_ROOT/ap/bin" "$ADB_ROOT/magisk"
	elif [ -n "${APATCH:-}" ] || [ -n "${APATCH_VER_CODE:-}" ]; then
		set -- "$ADB_ROOT/ap/bin" "$ADB_ROOT/ksu/bin" "$ADB_ROOT/magisk"
	else
		set -- "$ADB_ROOT/magisk" "$ADB_ROOT/ksu/bin" "$ADB_ROOT/ap/bin"
	fi
	for dir in "$@"; do
		if [ -f "$dir/$tool" ] && [ -x "$dir/$tool" ]; then
			printf '%s\n' "$dir/$tool"
			return 0
		fi
	done
	return 1
}

detect_manager() {
	if [ "$_ONN_TEST_MODE" = "1" ] && [ -n "${MOCK_MANAGER:-}" ]; then
		printf '%s\n' "$MOCK_MANAGER"
		return 0
	fi
	if [ -n "${KSU:-}" ] || [ -n "${KSU_VER_CODE:-}" ] || [ -x "$ADB_ROOT/ksu/bin/ksud" ]; then
		printf '%s\n' "kernelsu"
	elif [ -n "${APATCH:-}" ] || [ -n "${APATCH_VER_CODE:-}" ] || [ -x "$ADB_ROOT/ap/bin/apd" ]; then
		printf '%s\n' "apatch"
	elif [ -n "$_MAGISK_TMP" ] || [ -n "${MAGISK_VER_CODE:-}" ] || command -v magisk >/dev/null 2>&1 || [ -x "$ADB_ROOT/magisk/magisk" ]; then
		printf '%s\n' "magisk"
	else
		printf '%s\n' "unknown"
	fi
}

apply_sepolicy_live() {
	local rule="${1:-$_COMPAT_BASE/common/sepolicy.live.rule}" tool=""
	[ -f "$rule" ] || return 1
	if [ "$_ONN_TEST_MODE" = "1" ] && [ -n "${SEPOLICY_TOOL:-}" ] && [ -x "${SEPOLICY_TOOL:-}" ]; then
		"$SEPOLICY_TOOL" --live --apply "$rule"
		return $?
	fi
	if [ -n "$_MAGISK_TMP" ] && [ -x "$_MAGISK_TMP/magiskpolicy" ]; then
		"$_MAGISK_TMP/magiskpolicy" --live --apply "$rule"
		return $?
	fi
	tool=$(command -v magiskpolicy 2>/dev/null || true)
	if [ -n "$tool" ] && [ -x "$tool" ]; then
		"$tool" --live --apply "$rule"
		return $?
	fi
	tool=$(find_manager_tool magiskpolicy || true)
	if [ -n "$tool" ]; then
		"$tool" --live --apply "$rule"
		return $?
	fi
	tool=$(find_manager_tool ksud || command -v ksud 2>/dev/null || true)
	if [ -n "$tool" ] && [ -x "$tool" ]; then
		"$tool" sepolicy apply "$rule"
		return $?
	fi
	tool=$(find_manager_tool apd || command -v apd 2>/dev/null || true)
	if [ -n "$tool" ] && [ -x "$tool" ]; then
		"$tool" sepolicy apply "$rule"
		return $?
	fi
	return 1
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

validate_platform_compat() {
	local dev="$1" rel="$2" fw="$3"
	COMPAT_REASON=""
	if ! word_in_list "$dev" "$SUPPORTED_DEVICES"; then
		COMPAT_REASON="unsupported device '$dev' (expected: $SUPPORTED_DEVICES)"
		return 1
	fi
	if ! word_in_list "$rel" "$SUPPORTED_KERNELS"; then
		COMPAT_REASON="unsupported kernel '$rel'"
		return 1
	fi
	if ! word_in_list "$fw" "$SUPPORTED_FWS"; then
		COMPAT_REASON="unsupported firmware '$fw' (expected: $SUPPORTED_FWS)"
		return 1
	fi
	return 0
}

resolve_dvfel_ko() {
	local base="${1:-$_COMPAT_BASE}" rel="${2:-$(uname -r)}" cand
	cand="$base/ko/$rel/dvfel.ko"
	if [ -f "$cand" ] && [ ! -L "$cand" ]; then
		printf '%s\n' "$cand"
		return 0
	fi
	cand="$base/dvfel.ko"
	if [ -f "$cand" ] && [ ! -L "$cand" ]; then
		printf '%s\n' "$cand"
		return 0
	fi
	return 1
}

ensure_data_dir() {
	mkdir -p "$DATA"
	chmod 0700 "$DATA" 2>/dev/null || true
}

atomic_write_text() {
	local dst="$1" val="$2" tmp="$1.tmp.$$"
	rm -f "$tmp"
	if printf '%s\n' "$val" > "$tmp" && chmod 0600 "$tmp" 2>/dev/null && mv -f "$tmp" "$dst"; then
		return 0
	fi
	rm -f "$tmp"
	return 1
}

read_boot_id() {
	local bid=""
	if [ -r "$BOOT_ID_FILE" ]; then
		IFS= read -r bid < "$BOOT_ID_FILE" 2>/dev/null || true
	fi
	printf '%s\n' "$bid"
}

read_panic_count() {
	local c="0"
	if [ -f "$PANIC_COUNT_FILE" ] && [ ! -L "$PANIC_COUNT_FILE" ]; then
		IFS= read -r c < "$PANIC_COUNT_FILE" 2>/dev/null || true
	fi
	case "$c" in
	"" | *[!0-9]*) printf '0\n' ;;
	*) printf '%s\n' "$c" ;;
	esac
}

is_locked_out() {
	[ -f "$LOCKED_OUT_FILE" ] && [ ! -L "$LOCKED_OUT_FILE" ]
}

find_good_ko() {
	local moddir="${1:-$_COMPAT_BASE}" rel="${2:-$(uname -r)}" saved_rel=""
	if [ -f "$GOOD_KO_FILE" ] && [ ! -L "$GOOD_KO_FILE" ] && [ -f "$GOOD_REL_FILE" ] && [ ! -L "$GOOD_REL_FILE" ]; then
		IFS= read -r saved_rel < "$GOOD_REL_FILE" 2>/dev/null || true
		if [ "$saved_rel" = "$rel" ]; then
			printf '%s\n' "$GOOD_KO_FILE"
			return 0
		fi
	fi
	if [ -f "$moddir/dvfel-good.ko" ] && [ ! -L "$moddir/dvfel-good.ko" ]; then
		printf '%s\n' "$moddir/dvfel-good.ko"
		return 0
	fi
	return 1
}

save_good_ko() {
	local src="$1" rel="${2:-$(uname -r)}" tmp="$GOOD_KO_FILE.tmp.$$"
	ensure_data_dir
	[ -f "$src" ] && [ ! -L "$src" ] || return 1
	if [ -f "$GOOD_KO_FILE" ] && [ -f "$GOOD_REL_FILE" ] &&
	   [ "$(cat "$GOOD_REL_FILE" 2>/dev/null || true)" = "$rel" ] &&
	   cmp -s "$src" "$GOOD_KO_FILE" 2>/dev/null; then
		return 0
	fi
	rm -f "$tmp"
	if cp "$src" "$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$GOOD_KO_FILE" &&
	   atomic_write_text "$GOOD_REL_FILE" "$rel"; then
		return 0
	fi
	rm -f "$tmp"
	return 1
}

# Boot-scoped crash/panic guard:
# If insmod.pending exists from a DIFFERENT boot_id, the previous insmod/post-load panicked.
# Increment panic_count; on 1st panic, fall back to dvfel-good.ko if distinct; on >= MAX_PANIC_BOOTS,
# write locked_out + $MODDIR/disable and refuse further insmod until user reinstalls/resets.
panic_guard_check() {
	local target_ko="$1" moddir="${2:-$_COMPAT_BASE}" rel="${3:-$(uname -r)}" count cur_boot prev_boot="" prev_ko="" good_ko=""
	PANIC_RECOVERY_KO=""
	ensure_data_dir
	if is_locked_out; then
		: > "$moddir/disable" 2>/dev/null || true
		return 1
	fi
	count=$(read_panic_count)
	cur_boot=$(read_boot_id)
	if [ -f "$PANIC_PENDING" ] && [ ! -L "$PANIC_PENDING" ]; then
		{
			IFS= read -r prev_boot || true
			IFS= read -r prev_ko || true
		} < "$PANIC_PENDING"
		if [ -n "$prev_boot" ] && [ -n "$cur_boot" ] && [ "$prev_boot" != "$cur_boot" ]; then
			count=$((count + 1))
			atomic_write_text "$PANIC_COUNT_FILE" "$count"
			rm -f "$PANIC_PENDING"
			sync 2>/dev/null || true
		fi
	fi
	if [ "$count" -ge "$MAX_PANIC_BOOTS" ]; then
		atomic_write_text "$LOCKED_OUT_FILE" "panic_count=$count boot_id=$cur_boot prev_ko=$prev_ko"
		: > "$moddir/disable" 2>/dev/null || true
		rm -f "$PANIC_PENDING"
		sync 2>/dev/null || true
		return 1
	fi
	good_ko=$(find_good_ko "$moddir" "$rel" || true)
	if [ "$count" -gt 0 ] && [ -n "$good_ko" ] && ! cmp -s "$good_ko" "$target_ko"; then
		PANIC_RECOVERY_KO="$good_ko"
	fi
	return 0
}

panic_guard_arm() {
	local ko_path="$1" cur_boot
	ensure_data_dir
	cur_boot=$(read_boot_id)
	[ -n "$cur_boot" ] || cur_boot="no-boot-id"
	atomic_write_text "$PANIC_PENDING" "$cur_boot
$ko_path"
	sync 2>/dev/null || true
}

panic_guard_clear() {
	rm -f "$PANIC_PENDING"
	atomic_write_text "$PANIC_COUNT_FILE" "0" || true
}

panic_guard_reset() {
	local moddir="${1:-$_COMPAT_BASE}"
	rm -f "$PANIC_PENDING" "$LOCKED_OUT_FILE" "$moddir/disable"
	ensure_data_dir
	atomic_write_text "$PANIC_COUNT_FILE" "0" || true
}

# Parse settings.conf safely without sourcing shell code.
read_settings_conf() {
	local conf="$1" line k v
	MODE=auto; NITS=499; META=A; BADGE=1; WHEN=content
	DV_P7=0; VC1_HW=0; PQ_PURIST=0
	[ -f "$conf" ] && [ ! -L "$conf" ] || {
		LPOL=1
		return 0
	}
	while IFS='=' read -r k v || [ -n "$k" ]; do
		k=${k%%#*}
		case "$k" in "" | *[[:space:]]*) continue ;; esac
		v=${v%"$_CR"}
		case "$k=$v" in
		MODE=auto | MODE=displayled | MODE=lldv | MODE=off) MODE=$v ;;
		NITS=320 | NITS=372 | NITS=499 | NITS=578 | NITS=775 | NITS=1037) NITS=$v ;;
		META=A | META=B | META=C) META=$v ;;
		BADGE=0 | BADGE=1) BADGE=$v ;;
		WHEN=content) WHEN=content ;;
		WHEN=playback | WHEN=always) WHEN=always ;;
		DV_P7=0 | DV_P7=1) DV_P7=$v ;;
		VC1_HW=0 | VC1_HW=1) VC1_HW=$v ;;
		PQ_PURIST=0 | PQ_PURIST=1) PQ_PURIST=$v ;;
		esac
	done < "$conf"
	case "$WHEN" in
	always | playback) WHEN=always; LPOL=0 ;;
	*) WHEN=content; LPOL=1 ;;
	esac
	return 0
}

# Parse saved PQ parameters safely without sourcing shell code.
read_pq_saved() {
	local saved="$1" k v
	PQ_SAVED_AISR=""
	PQ_SAVED_AIPQ=""
	PQ_SAVED_DNLP=""
	PQ_SAVED_DNLP2=""
	PQ_SAVED_DNLP_DSW=""
	[ -f "$saved" ] && [ ! -L "$saved" ] || return 0
	while IFS='=' read -r k v || [ -n "$k" ]; do
		k=${k%%#*}
		case "$k" in "" | *[[:space:]]*) continue ;; esac
		v=${v%"$_CR"}
		case "$k=$v" in
		AISR=true | AISR=false | AISR=1 | AISR=0) PQ_SAVED_AISR=$v ;;
		esac
		case "$v" in
		"" | *[!0-9]*) continue ;;
		esac
		case "$k" in
		AIPQ_EN) PQ_SAVED_AIPQ=$v ;;
		DNLP_EN) PQ_SAVED_DNLP=$v ;;
		DNLP_EN_2) PQ_SAVED_DNLP2=$v ;;
		DNLP_EN_DSW) PQ_SAVED_DNLP_DSW=$v ;;
		esac
	done < "$saved"
	return 0
}

in_root_mntns() {
	if [ "$_ONN_TEST_MODE" = "1" ]; then
		"$@"
		return $?
	fi
	if [ -r "$PROC_ROOT/1/ns/mnt" ] && command -v nsenter >/dev/null 2>&1; then
		nsenter --mount="$PROC_ROOT/1/ns/mnt" -- "$@"
	else
		"$@"
	fi
}

set_prop_val() {
	local key="$1" val="$2" rtool=""
	if setprop "$key" "$val" 2>/dev/null; then
		if [ "$_ONN_TEST_MODE" = "1" ] || [ "$(getprop "$key" 2>/dev/null || true)" = "$val" ]; then
			return 0
		fi
	fi
	if [ "$_ONN_TEST_MODE" = "1" ]; then
		return 1
	fi
	rtool=$(find_manager_tool resetprop || command -v resetprop 2>/dev/null || true)
	if [ -n "$rtool" ] && [ -x "$rtool" ]; then
		"$rtool" "$key" "$val"
		return $?
	fi
	return 1
}

is_bind_mounted() {
	local target="$1"
	[ -n "$target" ] && [ -r "$MOUNTINFO_FILE" ] || return 1
	awk -v t="$target" '$5 == t { found=1; exit 0 } END { exit !found }' "$MOUNTINFO_FILE" 2>/dev/null
}

# Dynamically discover the hdmitx21 LTO-suffixed hdmitx_set_drm_pkt / hdmitx_set_vsif_pkt pair
# (disambiguating hdmitx21 vs hdmitx20 when both LTO hashes exist in /proc/kallsyms).
discover_hdmitx21_lto_syms() {
	local kfile="${1:-$KALLSYMS_FILE}" res="" drm="" vsif=""
	HDMITX_DRM_SYM=""
	HDMITX_VSIF_SYM=""
	[ -r "$kfile" ] || return 1
	res=$(awk '
		($2 == "t" || $2 == "T") {
			s = $3
			if (s ~ /\.cfi_jt$/ || s ~ /\.(db|DRM_DB)$/) next
			if (s ~ /^hdmitx21_.*\.[0-9a-f]{32}$/) {
				n = split(s, p, ".")
				has21[p[n]] = 1
			} else if (s ~ /^hdmitx_set_drm_pkt\.[0-9a-f]{32}$/) {
				n = split(s, p, ".")
				drm[p[n]] = s
			} else if (s ~ /^hdmitx_set_vsif_pkt\.[0-9a-f]{32}$/) {
				n = split(s, p, ".")
				vsif[p[n]] = s
			} else if (s == "hdmitx_set_drm_pkt") {
				bare_drm = s
			} else if (s == "hdmitx_set_vsif_pkt") {
				bare_vsif = s
			}
		}
		END {
			cnt = 0
			out = ""
			for (sfx in has21) {
				if ((sfx in drm) && (sfx in vsif)) {
					out = drm[sfx] " " vsif[sfx]
					cnt++
				}
			}
			if (cnt == 1) {
				print out
				exit 0
			}
			if (cnt == 0 && bare_drm != "" && bare_vsif != "") {
				print bare_drm " " bare_vsif
				exit 0
			}
			exit 1
		}
	' "$kfile" 2>/dev/null) || return 1
	drm=${res%% *}
	vsif=${res#* }
	case "$drm" in "" | "$res" | *[!A-Za-z0-9_.]*) return 1 ;; esac
	case "$vsif" in "" | *[!A-Za-z0-9_.]*) return 1 ;; esac
	HDMITX_DRM_SYM=$drm
	HDMITX_VSIF_SYM=$vsif
	return 0
}

ko_supports_param() {
	local ko="$1" pname="$2"
	[ -r "$ko" ] && [ -n "$pname" ] || return 1
	strings "$ko" 2>/dev/null | awk -v p="parm=$pname:" -v s="__param_$pname" '
		index($0, p) == 1 || $0 == s { ok=1; exit 0 }
		END { exit !ok }
	'
}

# Parse saved LLDV parameters safely without sourcing shell code.
read_saved_lldv() {
	local saved="$1" k v
	LL=0; OUT=""; EN=Y; POL=0
	[ -f "$saved" ] && [ ! -L "$saved" ] || return 0
	while IFS='=' read -r k v || [ -n "$k" ]; do
		v=${v%"$_CR"}
		case "$k=$v" in
		LL=0 | LL=1) LL=$v ;;
		OUT=0 | OUT=1 | OUT=2 | OUT="") OUT=$v ;;
		EN=Y | EN=N) EN=$v ;;
		POL=0 | POL=1 | POL=2) POL=$v ;;
		esac
	done < "$saved"
	return 0
}
