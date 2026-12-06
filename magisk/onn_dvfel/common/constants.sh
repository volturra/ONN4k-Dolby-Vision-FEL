# Pure, side-effect-free constants shared across module scripts, tools, and tests.
# Safe to source from any POSIX shell without modifying PATH, umask, or filesystem state.

MOD_ID=onn_dvfel
STATE_SUBDIR=onn_dvfel

SUPPORTED_DEVICES="jarvis2"
SUPPORTED_KERNELS="5.15.196-android14-11-g3d26c188ef7e-ab14657224"
SUPPORTED_FWS="15016191 15640252"

# Maximum distinct-boot insmod crashes before auto-disabling the module.
MAX_PANIC_BOOTS=2

DEFAULT_SYS_BIN=/system/bin
DEFAULT_PROC_ROOT=/proc
DEFAULT_SYS_ROOT=/sys
DEFAULT_ADB_ROOT=/data/adb
DEFAULT_DATA_DIR="/data/adb/$STATE_SUBDIR"
DEFAULT_APP_PKG=org.dvfel.settings
DEFAULT_APPDIR="/data/data/$DEFAULT_APP_PKG/files"

DEFAULT_AML_PARAMS=/sys/module/aml_media/parameters
DEFAULT_HDMITX=/sys/class/amhdmitx/amhdmitx0
DEFAULT_DVFEL_PARAMS=/sys/module/dvfel/parameters
DEFAULT_DISPLAY_MODE=/sys/class/display/mode
DEFAULT_DV_MODE=/sys/class/amdolby_vision/dv_mode
DEFAULT_DEBUG_DIR=/sys/kernel/debug/dvfel
DEFAULT_DEV_DVFEL=/dev/dvfel
DEFAULT_DVFEL_VERSION_FILE=/sys/module/dvfel/version
DEFAULT_MODULES_FILE=/proc/modules
DEFAULT_BOOT_ID_FILE=/proc/sys/kernel/random/boot_id
DEFAULT_ENV_BLOCK=/dev/block/by-name/env
DEFAULT_DROIDLOGIC_JAR=/vendor/framework/droidlogic.software.core.jar
DEFAULT_VENDOR_LIB_DIR=/vendor/lib
DEFAULT_C2_VDEC_SO=libcodec2_aml_video_decoder.so
DEFAULT_C2_STORE_SO=libvendor_c2componentstore.so
DEFAULT_MOUNTINFO_FILE=/proc/1/mountinfo
DEFAULT_AISR_PROP=persist.vendor.sys.aisr

REQUIRED_KERNEL_SYMBOLS="
READ_VPP_DV_REG
VSYNC_WR_DV_REG
VSYNC_WR_DV_REG_BITS
WRITE_VPP_DV_REG_BITS
dvel_receiver_event_fun
dv_toggle_frame
set_layer_display_canvas
dv_core1a_set
dv_core1b_set
tv_amdv_el_info
amdolby_vision_debug_store
amdv_parse_metadata
is_dovi_dual_layer_frame
uvm_get_hook_mod
uvm_put_hook_mod
v4lvideo_get_vf
init_file_private_data
amdv_parse_metadata_v2_stb
common_receiver_event_fun
amdv_vf_put
dv_vf_light_unreg_provider
amdv_wait_metadata_hw5
amdv_wait_metadata_v2
amdv_wait_metadata_v1
recv_common_dequeue_frame
get_output_mute
apply_stb_core_settings
amdolby_vision_process
dvel_swap_frame
is_amdv_graphic_on
clear_vframe_src_fmt
amdv_wait_metadata
vsync_isr
hdmitx_format_para_init
hdmi_vend_infoframe_rawset
commit_reg
hdmitx_set_drm_pkt.17779c1af08c73f32d908178815cddfb
hdmitx_set_vsif_pkt.17779c1af08c73f32d908178815cddfb
"
