#!/system/bin/sh
# v4.1 daemon guard: keep scene-daemon healthy without burning CPU.
#
# Design goals:
#   - LOW FREQUENCY: checks once every CHECK_INTERVAL seconds (default 600s).
#     This is NOT the old 10s polling. No logcat dumps, no prop writes here.
#   - Only touch logd when scene-daemon is actually dead (>1 zombie is also
#     treated as unhealthy). Unfreeze -> restart via Scene's own up.sh ->
#     re-freeze. The unfrozen window is kept as short as possible.
#   - Bounded retries and a simple state file so WebUI can report status.

MODDIR=${0%/*}
. "$MODDIR/common.sh"

CHECK_INTERVAL=600     # 10 minutes between routine checks
MAX_FAILS=3
STATUS="$MODDIR/guard.status"

write_status() {
  echo "$1" > "$STATUS" 2>/dev/null
}

guard_loop() {
  local fails=0 count n

  write_status "running"

  while true; do
    guard_enabled || { write_status "disabled"; exit 0; }

    # If user enabled logging, our job is suspended (logd must stay unfrozen).
    state=$(cat "$MODDIR/state" 2>/dev/null)
    if [ "$state" = "enabled" ]; then
      sleep "$CHECK_INTERVAL"
      continue
    fi

    # Scene not installed -> nothing to guard.
    if ! scene_installed; then
      sleep "$CHECK_INTERVAL"
      continue
    fi

    count=$(scene_daemon_count)

    # Healthy: exactly one daemon, and logd frozen. Nothing to do.
    if [ "$count" -eq 1 ]; then
      [ "$fails" -gt 0 ] && fails=0
      write_status "ok"
      sleep "$CHECK_INTERVAL"
      continue
    fi

    # Unhealthy: 0 daemons (dead) or >1 (pile-up). Repair with a short unfreeze.
    write_status "repairing count=$count"
    unfreeze_logd

    # Clear pile-up if any, then start a single clean daemon via Scene's up.sh.
    if [ "$count" -gt 1 ]; then
      killall -9 "$SCENE_DAEMON" 2>/dev/null
      sleep 1
    fi

    if restart_scene_daemon; then
      # Daemon is back with a live logd; now re-freeze.
      sleep 2
      freeze_logd
      fails=0
      write_status "repaired"
    else
      fails=$((fails + 1))
      write_status "repair-failed $fails/$MAX_FAILS"
      # Keep logd unfrozen so Scene stays usable if it cannot recover.
      if [ "$fails" -ge "$MAX_FAILS" ]; then
        write_status "giving-up"
        exit 1
      fi
    fi

    sleep "$CHECK_INTERVAL"
  done
}

# One-shot health check: repair a dead/piled-up daemon once, then exit.
# Used by WebUI disable/status so self-heal does not depend on a resident
# background process (KernelSU reaps nohup/setsid children).
check_once() {
  local count
  guard_enabled || return 0
  state=$(cat "$MODDIR/state" 2>/dev/null)
  [ "$state" = "enabled" ] && return 0
  scene_installed || return 0
  count=$(scene_daemon_count)
  if [ "$count" -eq 1 ]; then
    write_status "ok"
    return 0
  fi
  write_status "repairing count=$count"
  unfreeze_logd
  if [ "$count" -gt 1 ]; then
    killall -9 "$SCENE_DAEMON" 2>/dev/null
    sleep 1
  fi
  if restart_scene_daemon; then
    sleep 2
    freeze_logd
    write_status "repaired"
  else
    write_status "repair-failed (logd left unfrozen for Scene)"
  fi
  return 0
}

case "${1:-loop}" in
  check)
    check_once
    exit 0
    ;;
  loop)
    # v4.2: atomic mkdir lock instead of pid-file + cmdline grep (no pid reuse).
    GUARD_LOCK="$MODDIR/.guard.lock"
    lock_acquire "$GUARD_LOCK" || exit 0
    echo $$ > "$GUARD_PID" 2>/dev/null
    trap 'lock_release "$GUARD_LOCK"; rm -f "$GUARD_PID"; exit 0' EXIT INT TERM
    guard_loop
    ;;
esac
