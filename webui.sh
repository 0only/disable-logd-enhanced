#!/system/bin/sh
# Idempotent backend for the WebUI and the module action button.
MODDIR=${0%/*}
. "$MODDIR/common.sh"

action=${1:-status}

# Report log volume since logging was enabled.
# enable() clears the buffer and stamps a start time; status() reads it back.
# No separate 4-second sampling button is needed.
log_stats() {
  local start_ts=0 total=0 now secs tag count
  state=$(cat "$MODDIR/state" 2>/dev/null)
  [ -z "$state" ] && state=disabled
  if [ "$state" != "enabled" ]; then
    echo "stats_unavailable=logging disabled"
    return 0
  fi
  start_ts=$(cat "$MODDIR/stats_start" 2>/dev/null)
  [ -z "$start_ts" ] && start_ts=0
  now=$(date +%s)
  secs=$((now - start_ts))
  [ "$secs" -lt 0 ] && secs=0

  total=$(logcat -d -b all -v brief 2>/dev/null | wc -l)

  echo "stats_seconds=$secs"
  echo "stats_total=$total"
  logcat -d -b all -v brief 2>/dev/null \
    | awk -F'[/(]' 'NF>1 {print $2}' \
    | sort \
    | uniq -c \
    | sort -rn \
    | head -20 \
    | while read count tag; do
        echo "stat_tag=$tag count=$count"
      done
}

case "$action" in
  status)
    state=$(cat "$MODDIR/state" 2>/dev/null)
    [ -z "$state" ] && state=disabled
    pid=$(pidof logd 2>/dev/null | awk '{print $1}')
    [ -z "$pid" ] && pid=-
    tag=$(getprop log.tag 2>/dev/null)
    [ -z "$tag" ] && tag="(unset/default)"
    drestrict=$(cat /proc/sys/kernel/dmesg_restrict 2>/dev/null)
    [ -z "$drestrict" ] && drestrict=-
    if logd_is_frozen; then frozen=yes; else frozen=no; fi
    # v4.1: expose Scene daemon count and guard status.
    dcount=$(scene_daemon_count)
    gstatus=$(cat "$MODDIR/guard.status" 2>/dev/null)
    [ -z "$gstatus" ] && gstatus=idle
    if guard_enabled; then genabled=yes; else genabled=no; fi
    if scene_installed; then sinstalled=yes; else sinstalled=no; fi
    # v4.2: multi-target freeze info.
    extra_present=$(present_extra_targets)
    [ -z "$extra_present" ] && extra_present="(none)"
    extra_frozen=$(frozen_extra_count)
    echo "state=$state"
    echo "logd_pid=$pid"
    echo "log_tag=$tag"
    echo "dmesg_restrict=$drestrict"
    echo "logd_frozen=$frozen"
    echo "extra_targets=$extra_present"
    echo "extra_frozen=$extra_frozen"
    echo "scene_installed=$sinstalled"
    echo "scene_daemons=$dcount"
    echo "guard=$gstatus"
    echo "guard_enabled=$genabled"
    if [ "$state" = "enabled" ]; then
      log_stats
    else
      echo "stats_unavailable=logging disabled"
    fi
    ;;
  disable)
    apply_log_props
    trim_logs
    # v4.1: wait for Scene's daemon before freezing (short bounded wait,
    # since the user just tapped the toggle). Keeping logd alive still
    # avoids LSPosed's ctl.restart logd watchdog.
    start_logd >/dev/null 2>&1   # ensure a process exists to freeze
    wait_scene_daemon 15 >/dev/null 2>&1
    # v4.1.1: one-shot health check (no resident background process needed).
    # It repairs a dead/piled-up scene-daemon while logd is still unfrozen,
    # then freeze_logd inside check_once; fallback freeze if guard is off.
    if guard_enabled && [ -f "$MODDIR/guard.sh" ]; then
      sh "$MODDIR/guard.sh" check >/dev/null 2>&1
    fi
    logd_is_frozen || freeze_logd
    echo disabled > "$MODDIR/state"
    rm -f "$MODDIR/stats_start"
    echo "logging disabled; logd frozen"
    ;;
  enable)
    # Stop the guard first so it cannot re-freeze logd while logging is on.
    stop_guard
    unfreeze_logd
    restore_log_props
    start_logd
    # Start counting from now: clear buffer and record the timestamp.
    logcat -b all -c >/dev/null 2>&1
    echo "$(date +%s)" > "$MODDIR/stats_start"
    echo enabled > "$MODDIR/state"
    echo "logging enabled; logd running"
    ;;
  toggle)
    state=$(cat "$MODDIR/state" 2>/dev/null)
    if [ "$state" = "enabled" ]; then
      exec sh "$MODDIR/webui.sh" disable
    else
      exec sh "$MODDIR/webui.sh" enable
    fi
    ;;
  guard-on)
    echo on > "$GUARD_CONF"
    # Immediate one-shot check now; the resident guard continues after next boot.
    sh "$MODDIR/guard.sh" check >/dev/null 2>&1
    echo "guard enabled (resident guard starts on next boot)"
    ;;
  guard-off)
    echo off > "$GUARD_CONF"
    stop_guard
    echo "guard disabled"
    ;;
  *)
    echo "usage: webui.sh {status|enable|disable|toggle|guard-on|guard-off}"
    exit 1
    ;;
esac
exit 0
