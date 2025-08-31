#!/system/bin/sh
# ANDROID OPTIMIZER — SHIZUKU EDITION (No app management, no System/Props menu)
# Focus: system profiles, UI/GPU pacing, runtime/USAP, ZRAM, thermal/SoC,
# dev/ADB, network I/O, cleanup, restore/undo.
# Android 11–14. No fastboot/OEM unlock. No network auto-update.

# ========= Pretty =========
BOLD="$(printf '\033[1m')"; DIM="$(printf '\033[2m')"
RED="$(printf '\033[31m')"; GRN="$(printf '\033[32m')"; YEL="$(printf '\033[33m')"; CYA="$(printf '\033[36m')"; RST="$(printf '\033[0m')"
say(){ printf "%b\n" "$*"; }
ok(){  say "${GRN}[✓]${RST} $*"; }
warn(){ say "${YEL}[!]${RST} $*"; }
err(){ say "${RED}[X]${RST} $*"; }
divider(){ say "${DIM}---------------------------------------------${RST}"; }

# ========= Paths / State =========
STATE_DIR="/sdcard/andopt_state"
STATE="$STATE_DIR/restore.map"
LOG="$STATE_DIR/opt-$(date +%Y%m%d-%H%M%S).log"
mkdir -p "$STATE_DIR" 2>/dev/null
[ -f "$STATE" ] || : > "$STATE"

# ========= Globals / Flags =========
DRYRUN=0
HAVE_RP=0

# ========= Guards / Deps =========
require_shizuku(){
  if [ "$(id -u)" -ne 2000 ]; then
    err "Run from a Shizuku shell (uid must be 2000). Open Shizuku and start a shell."
    exit 1
  fi
}
has(){ command -v "$1" >/dev/null 2>&1; }
log(){ printf "%s | %s\n" "$(date '+%F %T')" "$*" >> "$LOG"; }

check_deps(){
  MISSING=""
  for c in settings device_config pm cmd dumpsys logcat reboot getprop; do
    if ! has "$c"; then MISSING="$MISSING $c"; fi
  done
  if has resetprop; then HAVE_RP=1; else HAVE_RP=0; fi
  [ -n "$MISSING" ] && warn "Missing tools:$MISSING (some features may be limited)."
  if [ $HAVE_RP -eq 1 ]; then ok "Magisk resetprop detected — ro.* changes & restore supported."
  else warn "No resetprop — ro.* changes limited (normal without root)."; fi
}

# ========= Settings/DeviceConfig helpers (backup + logging + dryrun) =========
sget(){ settings get "$1" "$2" 2>/dev/null; }
sput(){
  NS="$1"; KEY="$2"; VAL="$3"; OLD="$(sget "$NS" "$KEY")"
  log "SETTINGS $NS $KEY: '$OLD' -> '$VAL'"
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: settings put $NS $KEY '$VAL' (old '$OLD')"; return; fi
  grep -q "^settings,$NS,$KEY," "$STATE" 2>/dev/null || printf "settings,%s,%s,%s\n" "$NS" "$KEY" "$OLD" >> "$STATE"
  settings put "$NS" "$KEY" "$VAL" >/dev/null 2>&1 && ok "settings $NS $KEY=$VAL" || warn "settings $NS $KEY failed"
}
dget(){ device_config get "$1" "$2" 2>/dev/null; }
dput(){
  NS="$1"; KEY="$2"; VAL="$3"; OLD="$(dget "$NS" "$KEY")"
  log "DEVICE_CONFIG $NS:$KEY: '$OLD' -> '$VAL'"
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: device_config put $NS $KEY '$VAL' (old '$OLD')"; return; fi
  grep -q "^device_config,$NS,$KEY," "$STATE" 2>/dev/null || printf "device_config,%s,%s,%s\n" "$NS" "$KEY" "$OLD" >> "$STATE"
  device_config put "$NS" "$KEY" "$VAL" >/dev/null 2>&1 && ok "device_config $NS:$KEY=$VAL" || warn "device_config $NS:$KEY failed"
}
ask(){ printf "%s" "$1"; read ans; echo "$ans"; }

# ========= Internal Property helpers (no menu exposure) =========
prop_get(){ getprop "$1" 2>/dev/null; }
prop_backup_once(){ NAME="$1"; OLD="$2"; grep -q "^prop,$NAME," "$STATE" 2>/dev/null || printf "prop,%s,%s\n" "$NAME" "$OLD" >> "$STATE"; }
prop_set_smart(){
  NAME="$1"; VAL="$2"; OLD="$(prop_get "$NAME")"
  log "PROP set $NAME: '$OLD' -> '$VAL'"; prop_backup_once "$NAME" "$OLD"
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: set $NAME='$VAL' via $([ $HAVE_RP -eq 1 ] && echo resetprop || echo setprop)"; return; fi
  if [ $HAVE_RP -eq 1 ]; then resetprop -n "$NAME" "$VAL" >/dev/null 2>&1 && { ok "resetprop $NAME=$VAL"; return; }; warn "resetprop failed; trying setprop…"; fi
  setprop "$NAME" "$VAL" >/dev/null 2>&1 && ok "setprop $NAME=$VAL" || err "Failed to set $NAME"
}

# ========= Device identification =========
prop(){ getprop "$1" 2>/dev/null; }
sanitize(){ echo "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[[:space:]]\+/_/g;s/[^a-z0-9._-]//g'; }
detect_device_keys(){
  BRAND="$(sanitize "$(prop ro.product.brand)")"
  MODEL_RAW="$(prop ro.product.model)"; MODEL="$(sanitize "$MODEL_RAW")"
  DEVICE="$(sanitize "$(prop ro.product.device)")"; [ -z "$DEVICE" ] && DEVICE="$(sanitize "$(prop ro.product.vendor.device)")"
  PRODUCT="$(sanitize "$(prop ro.product.product)")"; [ -z "$PRODUCT" ] && PRODUCT="$(sanitize "$(prop ro.product.name)")"
  SOC="$(prop ro.soc.model)"; SDK="$(prop ro.build.version.sdk)"; FP="$(prop ro.build.fingerprint)"
}
banner(){
  clear 2>/dev/null
  say "${CYA}${BOLD}
=================================================
       ANDROID OPTIMIZER — SHIZUKU EDITION
=================================================${RST}"
  say "Logs -> $LOG"
}
device_info(){
  detect_device_keys
  divider
  say "${CYA}${BOLD}• Device Info${RST}"
  say " Brand  : ${BRAND}"
  say " Model  : ${MODEL_RAW}"
  say " Device : ${DEVICE}   Product : ${PRODUCT}"
  say " SoC    : ${SOC}"
  say " Android: $(prop ro.build.version.release) (SDK ${SDK})"
  say " Build  : $(prop ro.build.id)"
  say " FP     : ${FP}"
  say " AVB    : $(prop ro.boot.vbmeta.device_state) / $(prop ro.boot.verifiedbootstate)"
  say " USB    : $(prop sys.usb.state)"
  divider
}

# ========= Profiles / Tweaks =========
profile_animations_fast(){ sput global window_animation_scale 0.85; sput global transition_animation_scale 0.85; sput global animator_duration_scale 0.85; sput system window_animation_scale 0.85; sput system transition_animation_scale 0.85; sput system animator_duration_scale 0.85; ok "Animations set to 0.85x."; }
profile_animations_off(){ sput global window_animation_scale 0; sput global transition_animation_scale 0; sput global animator_duration_scale 0; sput system window_animation_scale 0; sput system transition_animation_scale 0; sput system animator_duration_scale 0; ok "Animations OFF."; }
profile_ui_gpu(){ sput global debug.sf.latch_unsignaled 1; sput global debug.sf.enable_gl_backpressure 1; sput global debug.egl.buffcount 3; sput global debug.hwui.renderer skiagl; sput global debug.hwui.disable_vsync 0; ok "UI/GPU pacing tweaks applied."; }
profile_runtime(){ dput runtime_native_boot use_generational_gc true; dput runtime_native use_app_image_startup_cache true; dput runtime_native usap_pool_enabled true; dput runtime_native usap_pool_size_min 2; dput runtime_native usap_pool_size_max 6; dput runtime_native usap_refill_threshold 2; ok "Runtime/GC/USAP hints applied."; }
profile_memory(){ sput global sys.sysctl.swappiness 100; prop_set_smart "persist.sys.zram.daily_quota" "4194304"; ok "Memory hints applied (swappiness/zram quota)."; }
profile_network_io(){ sput global net.tcp.default_init_rwnd 10; sput global net.tcp.buffersize.default "4096,87380,6291456,4096,16384,6291456"; sput global net.tcp.buffersize.wifi "524288,1048576,2097152,262144,524288,1048576"; ok "Network/I-O buffers applied."; }
profile_balanced(){ profile_animations_fast; profile_ui_gpu; profile_runtime; sput global debug.performance.tuning 1; ok "Balanced profile applied."; }
profile_gaming(){ profile_animations_off; profile_ui_gpu; profile_runtime; profile_memory; sput global debug.performance.tuning 1; sput global debug.cpuprio 7; sput global debug.gpuprio 7; ok "Gaming profile applied. Reboot recommended."; }
profile_battery(){ profile_animations_fast; sput secure low_power 1; sput global debug.performance.tuning 0; sput global debug.cpuprio 0; sput global debug.gpuprio 0; sput global debug.sf.enable_gl_backpressure 1; sput global sys.sysctl.swappiness 60; ok "Battery profile applied."; }
profile_streamer(){ sput global window_animation_scale 1.0; sput global transition_animation_scale 1.0; sput global animator_duration_scale 1.0; profile_ui_gpu; dput runtime_native usap_pool_enabled true; dput runtime_native usap_pool_size_min 3; dput runtime_native usap_pool_size_max 8; sput global debug.performance.tuning 1; ok "Streamer profile applied."; }

# ========= ZRAM presets =========
to_mb(){ echo $(( $1 * 1024 )); }
zram_apply_mb(){ MB="$1"; prop_set_smart "persist.sys.zram.ram_expand_size" "$MB"; ok "ZRAM size set to ${MB} MB (reboot may be required)."; }
zram_preset_menu(){
  say ""; say "${BOLD}ZRAM size presets${RST}"
  say " 1) Disable / ROM default (0)"
  say " 2) 4 GB"; say " 3) 6 GB"; say " 4) 8 GB"; say " 5) 10 GB"; say " 6) 12 GB"; say " 7) 16 GB"
  say " 8) Custom… (MB/GiB)"; printf "%s" "Choose: "; read CH
  case "$CH" in
    1) zram_apply_mb 0 ;;
    2) zram_apply_mb "$(to_mb 4)" ;;
    3) zram_apply_mb "$(to_mb 6)" ;;
    4) zram_apply_mb "$(to_mb 8)" ;;
    5) zram_apply_mb "$(to_mb 10)" ;;
    6) zram_apply_mb "$(to_mb 12)" ;;
    7) zram_apply_mb "$(to_mb 16)" ;;
    8)
      printf "%s" "Enter size (e.g., 2048, 4G, 1.5G): "; read SZ
      U="$(echo "$SZ" | tr '[:lower:]' '[:upper:]' | tr -d ' ')"
      case "$U" in
        0) MB=0 ;;
        *G)
          N="${U%G}"
          if echo "$N" | grep -q '\.'; then INT="${N%.*}"; [ -z "$INT" ] && INT=0; FRAC="${N#*.}"; FRAC="$(echo "$FRAC" | cut -c1)"; [ -z "$FRAC" ] && FRAC=0; MB=$(( INT*1024 + (FRAC*1024)/10 ))
          else MB=$(( N*1024 )); fi ;;
        *M) MB="${U%M}" ;;
        *) echo "$U" | grep -q '^[0-9]\+$' || { err "Invalid size."; return; }; MB="$U" ;;
      esac
      case "$MB" in *[!0-9]*|"") err "Invalid size."; return ;; esac
      zram_apply_mb "$MB"
      ;;
    *) warn "No change." ;;
  esac
}

# ========= App Compilation (system-wide only) =========
compile_all_speed_profile(){
  say "${BOLD}Compiling ALL apps with speed-profile…${RST}"
  log "cmd package compile -m speed-profile -f -a"
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: compile all"; return; fi
  if cmd package compile -m speed-profile -f -a >/dev/null 2>&1; then ok "Queued speed-profile for all apps."
  else
    warn "Blocked; trying bg-dexopt-job…"
    if cmd package bg-dexopt-job >/dev/null 2>&1; then ok "Triggered background dexopt."; else warn "bg-dexopt-job failed."; fi
  fi
}

# ========= System Cleanup & Exports =========
clear_logs(){ if [ "$DRYRUN" -eq 1 ]; then say "DRY: clear logcat / batterystats / gfxinfo"; return; fi
  logcat -c >/dev/null 2>&1 && ok "Cleared logcat." || warn "logcat clear blocked."
  dumpsys batterystats --reset >/dev/null 2>&1 && ok "Reset batterystats." || warn "batterystats reset blocked."
  dumpsys gfxinfo reset >/dev/null 2>&1 && ok "Reset gfx frame stats." || warn "gfxinfo reset blocked."
}
export_props_csv(){ OUT="$STATE_DIR/props-$(date +%Y%m%d-%H%M%S).csv"; getprop | awk -F'[][]' 'NF>=4{gsub(/,/, " "); printf "\"%s\",\"%s\"\n",$2,$4}' > "$OUT"; ok "Exported getprop -> $OUT"; }

# ========= Dev/ADB convenience =========
enable_dev_adb(){ sput global development_settings_enabled 1; sput global adb_enabled 1; sput global enable_adb 1; sput global adb_wifi_enabled 1; ok "Developer options + ADB toggled on."; }

# ========= Device Policy (DO/PO/Admin) =========
dpm_status(){ divider; say "${CYA}${BOLD}• Device Policy Status${RST}"; dumpsys device_policy 2>/dev/null | sed -n '1,180p'; divider; say "Provisioned: $(sget global device_provisioned)"; say "User setup complete: $(sget secure user_setup_complete)"; divider; }
detect_testdpc(){ if pm list packages | grep -q 'com.afwsamples.testdpc'; then echo "com.afwsamples.testdpc/.DeviceAdminReceiver"; else echo ""; fi; }
set_active_admin(){ DEFAULT="$(detect_testdpc)"; say "Format: package/.Receiver"; COMP="$(ask "Active Admin component${DEFAULT:+ [$DEFAULT]}: ")"; [ -z "$COMP" ] && COMP="$DEFAULT"; [ -z "$COMP" ] && { warn "No component."; return; }
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: dpm set-active-admin --user 0 $COMP"; return; fi
  dpm set-active-admin --user 0 "$COMP" >/dev/null 2>&1 && ok "Active admin set: $COMP" || err "Failed to set active admin."
}
clear_active_admin(){ DEFAULT="$(detect_testdpc)"; COMP="$(ask "Admin component to remove${DEFAULT:+ [$DEFAULT]}: ")"; [ -z "$COMP" ] && COMP="$DEFAULT"; [ -z "$COMP" ] && { warn "No component."; return; }
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: dpm remove-active-admin --user 0 $COMP"; return; fi
  dpm remove-active-admin --user 0 "$COMP" >/dev/null 2>&1 && ok "Active admin removed." || err "Failed to remove admin."
}
set_profile_owner(){ DEFAULT="$(detect_testdpc)"; COMP="$(ask "Profile Owner component${DEFAULT:+ [$DEFAULT]}: ")"; [ -z "$COMP" ] && COMP="$DEFAULT"; [ -z "$COMP" ] && { warn "No component."; return; }
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: dpm set-profile-owner $COMP"; return; fi
  dpm set-profile-owner "$COMP" >/dev/null 2>&1 && ok "Profile Owner set: $COMP" || err "Failed to set Profile Owner."
}
set_device_owner(){
  PROV="$(sget global device_provisioned)"; if [ "$PROV" = "1" ]; then err "Device already provisioned; Android blocks setting Device Owner now."; warn "Factory reset first, then run again (or use QR provisioning)."; return; fi
  DEFAULT="$(detect_testdpc)"; COMP="$(ask "DEVICE OWNER component${DEFAULT:+ [$DEFAULT]}: ")"; [ -z "$COMP" ] && COMP="$DEFAULT"; [ -z "$COMP" ] && { warn "No component."; return; }
  say "${RED}${BOLD}Setting DEVICE OWNER: $COMP${RST}"; say "${RED}Removing DO typically requires FACTORY RESET.${RST}"
  Y="$(ask 'Proceed? [y/N]: ')"; [ "$Y" = "y" ] || [ "$Y" = "Y" ] || { warn "Aborted."; return; }
  if [ "$DRYRUN" -eq 1 ]; then say "DRY: dpm set-device-owner $COMP"; return; fi
  dpm set-device-owner "$COMP" >/dev/null 2>&1 && ok "Device Owner set: $COMP" || err "Failed to set Device Owner."
}

# ========= Thermal & SoC helpers/menus =========
has_cmd(){ cmd "$1" >/dev/null 2>&1; }
soc_vendor(){ V="$(prop ro.soc.manufacturer)"; [ -z "$V" ] && V="$(prop ro.board.platform)"; echo "$V" | tr '[:upper:]' '[:lower:]'; }
thermal_supports_override(){ cmd thermalservice -h 2>/dev/null | grep -qi 'override-status'; }
thermal_set_status(){
  TGT="$1"
  if thermal_supports_override; then
    case "$TGT" in
      RESET) cmd thermalservice override-status reset >/dev/null 2>&1 && ok "Thermal status reset" || warn "thermal reset failed" ;;
      NONE|LIGHT|MODERATE|SEVERE|CRITICAL|EMERGENCY) cmd thermalservice override-status "$TGT" >/dev/null 2>&1 && ok "Thermal -> $TGT" || warn "thermal override failed" ;;
      *) warn "Unknown thermal state: $TGT" ;;
    esac
  else warn "Thermal override not supported on this ROM."; fi
}
power_fixed_perf(){ VAL="$1"; if cmd power -h 2>/dev/null | grep -qi 'set-fixed-performance-mode-enabled'; then cmd power set-fixed-performance-mode-enabled "$VAL" >/dev/null 2>&1 && ok "Fixed performance = $VAL" || warn "Failed fixed-perf"; else warn "Fixed performance mode not supported."; fi; }
device_idle_disable(){ if cmd deviceidle -h >/dev/null 2>&1; then cmd deviceidle disable >/dev/null 2>&1 && ok "Device Idle disabled" || warn "deviceidle disable failed"; else warn "deviceidle not present."; fi; }
device_idle_enable(){ if cmd deviceidle -h >/dev/null 2>&1; then cmd deviceidle enable >/dev/null 2>&1 && ok "Device Idle enabled" || warn "deviceidle enable failed"; else warn "deviceidle not present."; fi; }
game_driver_all(){ V="$1"; sput global game_driver_all_apps "$V"; }
ui_pacing_triple(){ sput global debug.egl.buffcount 3; sput global debug.sf.enable_gl_backpressure 1; ok "Triple buffering + backpressure on."; }
ui_pacing_lean(){ sput global debug.egl.buffcount 2; sput global debug.sf.enable_gl_backpressure 0; ok "Lean buffers (lower latency) applied."; }

thermal_menu(){
  divider; say "${BOLD}Thermal / Performance controls${RST}"
  say " 1) Thermal: RESET (ROM control)"
  say " 2) Thermal: NONE (no throttling hint)"
  say " 3) Thermal: LIGHT"
  say " 4) Thermal: MODERATE"
  say " 5) Thermal: SEVERE"
  say " 6) Thermal: CRITICAL"
  say " 7) Fixed Performance Mode: ENABLE"
  say " 8) Fixed Performance Mode: DISABLE"
  say " 9) Disable Device Idle (Doze)"
  say "10) Enable Device Idle (Doze)"
  say "11) Game Driver for ALL apps: FORCE"
  say "12) Game Driver for ALL apps: DEFAULT"
  say " 0) Back"
  printf "%s" "Choose: "; read CH
  case "$CH" in
    1) thermal_set_status RESET ;; 2) thermal_set_status NONE ;; 3) thermal_set_status LIGHT ;;
    4) thermal_set_status MODERATE ;; 5) thermal_set_status SEVERE ;; 6) thermal_set_status CRITICAL ;;
    7) power_fixed_perf true ;; 8) power_fixed_perf false ;;
    9) device_idle_disable ;; 10) device_idle_enable ;;
    11) game_driver_all 1 ;; 12) game_driver_all 0 ;;
    0) return ;; *) warn "Invalid." ;;
  esac
}
qualcomm_menu(){
  divider; say "${BOLD}Qualcomm / Snapdragon (Adreno) tweaks${RST}"
  say " 1) UI pacing: Triple buffer + backpressure (smooth)"
  say " 2) UI pacing: Lean buffers (lower latency)"
  say " 3) Game Driver: FORCE for all apps"
  say " 4) Game Driver: DEFAULT"
  say " 5) SurfaceFlinger early phase offsets (100µs)"
  say " 0) Back"
  printf "%s" "Choose: "; read CH
  case "$CH" in
    1) ui_pacing_triple ;; 2) ui_pacing_lean ;; 3) game_driver_all 1 ;; 4) game_driver_all 0 ;;
    5) sput global debug.sf.early_phase_offset_ns 100000; sput global debug.sf.early_app_phase_offset_ns 100000; sput global debug.sf.early_gl_phase_offset_ns 100000; sput global debug.sf.early_gl_app_phase_offset_ns 100000; sput global debug.sf.high_fps_early_phase_offset_ns 100000; sput global debug.sf.high_fps_early_gl_phase_offset_ns 100000; ok "Early phase offsets applied." ;;
    0) return ;; *) warn "Invalid." ;;
  esac
}
mediatek_menu(){
  divider; say "${BOLD}MediaTek tweaks${RST}"
  say " 1) UI pacing: Triple buffer + backpressure (smooth)"
  say " 2) UI pacing: Lean buffers (lower latency)"
  say " 3) Favor consistent frame pacing (latch_unsignaled on)"
  say " 4) Conservative SF timings (120µs)"
  say " 0) Back"
  printf "%s" "Choose: "; read CH
  case "$CH" in
    1) ui_pacing_triple ;; 2) ui_pacing_lean ;; 3) sput global debug.sf.latch_unsignaled 1; ok "Latch unsignaled enabled." ;;
    4) sput global debug.sf.early_phase_offset_ns 120000; sput global debug.sf.early_app_phase_offset_ns 120000; sput global debug.sf.early_gl_phase_offset_ns 120000; sput global debug.sf.early_gl_app_phase_offset_ns 120000; ok "Conservative SF offsets applied." ;;
    0) return ;; *) warn "Invalid." ;;
  esac
}
exynos_menu(){
  divider; say "${BOLD}Exynos / Samsung hints${RST}"
  say " 1) UI pacing: Triple buffer + backpressure (smooth)"
  say " 2) UI pacing: Lean buffers (lower latency)"
  say " 3) Keep animations 1.0x + pacing (stable feel)"
  say " 0) Back"
  printf "%s" "Choose: "; read CH
  case "$CH" in
    1) ui_pacing_triple ;; 2) ui_pacing_lean ;;
    3) sput global window_animation_scale 1.0; sput global transition_animation_scale 1.0; sput global animator_duration_scale 1.0; ui_pacing_triple ;;
    0) return ;; *) warn "Invalid." ;;
  esac
}
soc_menu(){
  divider; V="$(soc_vendor)"; say "${BOLD}SoC-specific tweaks${RST} — detected: ${BOLD}$V${RST}"
  say " 1) Snapdragon / Qualcomm"; say " 2) MediaTek"; say " 3) Exynos / Samsung"; say " 0) Back"
  printf "%s" "Choose: "; read CH
  case "$CH" in
    1) qualcomm_menu ;; 2) mediatek_menu ;; 3) exynos_menu ;; 0) return ;; *) warn "Invalid." ;;
  esac
}

# ========= Restore / Undo / State mgmt =========
restore_all(){
  [ ! -f "$STATE" ] && { warn "No saved state ($STATE)."; return; }
  say "${BOLD}Restoring previous values…${RST}"
  while IFS=, read TYPE NS KEY OLD; do
    case "$TYPE" in
      settings)
        if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then settings delete "$NS" "$KEY" >/dev/null 2>&1 || settings put "$NS" "$KEY" "" >/dev/null 2>&1
        else settings put "$NS" "$KEY" "$OLD" >/dev/null 2>&1; fi
        ;;
      device_config)
        if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then device_config delete "$NS" "$KEY" >/dev/null 2>&1 || device_config put "$NS" "$KEY" ""
        else device_config put "$NS" "$KEY" "$OLD" >/dev/null 2>&1; fi
        ;;
      prop)
        if [ $HAVE_RP -eq 1 ]; then
          if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then resetprop -d "$NS" >/dev/null 2>&1 || setprop "$NS" ""
          else resetprop -n "$NS" "$OLD" >/dev/null 2>&1 || setprop "$NS" "$OLD"; fi
        else
          if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then setprop "$NS" "" >/dev/null 2>&1
          else setprop "$NS" "$OLD" >/dev/null 2>&1; fi
        fi
        ;;
    esac
  done < "$STATE"
  ok "Restore pass complete."
}
undo_last(){
  [ ! -s "$STATE" ] && { warn "Nothing to undo."; return; }
  LAST="$(tail -n1 "$STATE")"
  TYPE="$(echo "$LAST" | cut -d, -f1)"
  NS="$(echo "$LAST" | cut -d, -f2)"
  KEY="$(echo "$LAST" | cut -d, -f3)"
  OLD="$(echo "$LAST" | cut -d, -f4-)"
  case "$TYPE" in
    settings)
      if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then settings delete "$NS" "$KEY" >/dev/null 2>&1 || settings put "$NS" "$KEY" ""
      else settings put "$NS" "$KEY" "$OLD" >/dev/null 2>&1; fi
      ;;
    device_config)
      if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then device_config delete "$NS" "$KEY" >/dev/null 2>&1 || device_config put "$NS" "$KEY" ""
      else device_config put "$NS" "$KEY" "$OLD" >/dev/null 2>&1; fi
      ;;
    prop)
      if [ $HAVE_RP -eq 1 ]; then
        if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then resetprop -d "$NS" >/dev/null 2>&1 || setprop "$NS" ""
        else resetprop -n "$NS" "$OLD" >/dev/null 2>&1 || setprop "$NS" "$OLD"; fi
      else
        if [ "$OLD" = "null" ] || [ -z "$OLD" ]; then setprop "$NS" "" >/dev/null 2>&1
        else setprop "$NS" "$OLD" >/dev/null 2>&1; fi
      fi
      ;;
  esac
  sed -i '$d' "$STATE" 2>/dev/null
  ok "Undid last change: $TYPE $NS ${KEY:-}"
}
reset_state(){ rm -f "$STATE" 2>/dev/null; : > "$STATE"; ok "Cleared saved-state map. Future tweaks will back up fresh."; }
toggle_dryrun(){ if [ "$DRYRUN" -eq 1 ]; then DRYRUN=0; ok "Dry-run OFF (changes apply)"; else DRYRUN=1; ok "Dry-run ON (preview only)"; fi }

# ========= Menu =========
menu(){
  say ""
  say "${BOLD}Main Menu${RST}"
  say " 1) Device info"
  say " 2) Enable Developer Options + ADB"
  say " 3) Apply Profile: Balanced"
  say " 4) Apply Profile: Gaming"
  say " 5) Apply Profile: Battery"
  say " 6) Apply Profile: Streamer (stable pacing)"
  say " 7) Tweak: Animation = Fast (0.85x)"
  say " 8) Tweak: Animation = Off (0x)"
  say " 9) Tweak: UI/GPU pacing (SF/HWUI)"
  say "10) Tweak: Runtime/GC/USAP"
  say "11) ZRAM: Presets (4/6/8/10/12/16 GB or Custom)"
  say "12) Tweak: Network / I-O buffers"
  say "13) Compile ALL apps (speed-profile)"
  say "14) CLEANUP logs + gfx + batterystats"
  say "15) EXPORT getprop to CSV"
  say "—— Device Policy —————————————————————"
  say "16) DPM Status (Device/Work/Admins)"
  say "17) Set ACTIVE ADMIN (legacy DA)"
  say "18) Remove ACTIVE ADMIN"
  say "19) Set PROFILE OWNER (Work Profile)"
  say "20) Set DEVICE OWNER (fresh device only)"
  say "—— Device/SoC ———————————————————————"
  say "21) Thermal / Performance menu"
  say "22) SoC-specific tweaks (Snapdragon / MediaTek / Exynos)"
  say "—— Restore / State ———————————————————"
  say "23) RESTORE previous values (all)"
  say "24) UNDO last change (surgical)"
  say "25) RESET saved-state map"
  say " 0) Exit"
  printf "%s" "Choose: "
}

# ========= One-shot CLI =========
quick_help(){ say "${BOLD}One-shot usage:${RST}"; say "  sh android-opt.sh balanced|gaming|battery|streamer|cleanup"; }
oneshot(){
  case "$1" in
    balanced) profile_balanced ;;
    gaming)   profile_gaming ;;
    battery)  profile_battery ;;
    streamer) profile_streamer ;;
    cleanup)  clear_logs ;;
    help|--help|-h) quick_help ;;
    *) err "Unknown oneshot '$1'"; quick_help; return 1 ;;
  esac
  return 0
}

# ========= Main =========
main(){
  require_shizuku
  banner
  check_deps

  if [ -n "$1" ]; then
    oneshot "$1"; exit $?
  fi

  while true; do
    menu
    read CH
    case "$CH" in
      1) device_info ;;
      2) enable_dev_adb ;;
      3) profile_balanced ;;
      4) profile_gaming ;;
      5) profile_battery ;;
      6) profile_streamer ;;
      7) profile_animations_fast ;;
      8) profile_animations_off ;;
      9) profile_ui_gpu ;;
      10) profile_runtime ;;
      11) zram_preset_menu ;;
      12) profile_network_io ;;
      13) compile_all_speed_profile ;;
      14) clear_logs ;;
      15) export_props_csv ;;
      16) dpm_status ;;
      17) set_active_admin ;;
      18) clear_active_admin ;;
      19) set_profile_owner ;;
      20) set_device_owner ;;
      21) thermal_menu ;;
      22) soc_menu ;;
      23) restore_all ;;
      24) undo_last ;;
      25) reset_state ;;
      0) ok "Done. Log saved at $LOG"; exit 0 ;;
      *) err "Invalid choice." ;;
    esac
    divider
  done
}

main "$@"

