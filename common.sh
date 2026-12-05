#!/system/bin/sh
# Shared helpers for Disable Logd Enhanced (v4.2 multi-target cgroup freeze).
# Caller must set MODDIR to the module directory before sourcing this file.
#
# v4.2 CHANGE (multi-target):
#   freeze_targets() now puts logd AND all present log/diag daemons listed in
#   targets.conf into one cgroup freezer (CPU 0, sockets intact, reversible).
#   statsd is excluded because Scene's battery stats depend on it. Added atomic
#   mkdir lock (lock_acquire/release) and clean uninstall of modules_update.
#
# v4.1 CHANGE (Scene compatibility):
#   v4.0 froze logd at boot before Scene's daemon was ready. scene-daemon reads
#   logcat during init; a frozen logd makes that read block forever, so Scene
#   keeps respawning it (241 zombies observed) and device-id times out with
#   "无法获取设备标识". v4.1 waits for scene-daemon to be up before freezing,
#   and runs a LOW-FREQUENCY guard that unfreezes logd only while restarting a
#   dead daemon, then re-freezes it. No 10s polling, no logcat dumps in guard.
#
# WHY CGROUP FREEZE (v4.0):
#   `stop logd` deletes /dev/socket/logd*. LSPosed's logcat reader sees
#   "No such file or directory", logs "Logd maybe crashed" ~19 times, then
#   issues `ctl.restart logd`, bringing logd back (verified in dmesg 2026-12-03).
#   That restart happens ~10 min after boot, long after any boot-window stop.
#
#   cgroup v2 freezer instead keeps logd ALIVE (sockets intact) but frozen at
#   kernel level: 0 CPU, no log processing, and LSPosed never sees a crash.
#   Verified on MIX4/HyperOS: writing logd's pid into an own cgroup with
#   cgroup.freeze=1 -> CPU 64->64 jiffies after 30 log writes, 0 logs processed.
#
# Anti-detection (kept from v3.0.1):
#   - NO resetprop on log properties (no property-area holes / Chunqiu).
#   - size props cleared with setprop only.
#   - dmesg_restrict is a sysctl: no property-area impact.
#   - NO resetprop --delete (leaves deleted slots / "行为不可逆残留").

RESETPROP=$(command -v resetprop 2>/dev/null)
[ -n "$RESETPROP" ] || RESETPROP=/data/adb/magisk/resetprop

LOG_SIZE_KEYS="persist.logd.size persist.logd.size.crash persist.logd.size.system persist.logd.size.main"

DMESG_RESTRICT=/proc/sys/kernel/dmesg_restrict

# Dedicated freezer cgroup (NOT the system /frozen cgroup used by Android's
# cached-app freezer, which can be cleared and would unfreeze logd).
CG=/sys/fs/cgroup/logd_frozen
FREEZEFILE="$CG/cgroup.freeze"

# ---------- dmesg_restrict sysctl (no property-area effect) ----------
backup_sysctl() {
  local val
  val=$(cat "$DMESG_RESTRICT" 2>/dev/null)
  [ -z "$val" ] && val=0
  echo "dmesg_restrict=$val" > "$MODDIR/backup.sysctl"
}

apply_dmesg_restrict() {
  echo 1 > "$DMESG_RESTRICT" 2>/dev/null || su -c "echo 1 > $DMESG_RESTRICT" >/dev/null 2>&1
}

restore_dmesg_restrict() {
  local val=0
  [ -f "$MODDIR/backup.sysctl" ] && val=$(sed -n 's/^dmesg_restrict=//p' "$MODDIR/backup.sysctl" 2>/dev/null)
  [ -z "$val" ] && val=0
  echo "$val" > "$DMESG_RESTRICT" 2>/dev/null || su -c "echo $val > $DMESG_RESTRICT" >/dev/null 2>&1
}

# ---------- property backup/restore ----------
backup_props() {
  local key val out
  out="$MODDIR/backup.props"
  : > "$out"
  for key in $LOG_SIZE_KEYS; do
    val=$(getprop "$key" 2>/dev/null)
    echo "$key=$val" >> "$out"
  done
  backup_sysctl
}

apply_log_props() {
  local key
  for key in $LOG_SIZE_KEYS; do
    setprop "$key" "" >/dev/null 2>&1
  done
  apply_dmesg_restrict
}

restore_log_props() {
  local key val
  if [ -f "$MODDIR/backup.props" ]; then
    while IFS='=' read -r key val; do
      [ -z "$key" ] && continue
      setprop "$key" "$val" >/dev/null 2>&1
    done < "$MODDIR/backup.props"
  fi
  restore_dmesg_restrict
}

trim_logs() {
  logcat -b all -c >/dev/null 2>&1
  logcat -b all -G 64K >/dev/null 2>&1
}

# ---------- cgroup v2 freezer: core of v4.x ----------
# Dedicated cgroup for log processes. Keeping them ALIVE (sockets intact) but
# frozen at kernel level: 0 CPU, no log processing, LSPosed won't restart logd.
# v4.2: freeze logd + extra log/diag processes in ONE cgroup (multi-target).
# statsd is INTENTIONALLY excluded: Scene's battery stats depend on it.
DEFAULT_EXTRA_TARGETS="miteelog tombstoned traced diag-router ipacm-diag qseelogd cnss_diag"
TARGETS_CONF="$MODDIR/targets.conf"

# Extra targets come from targets.conf if present, else the built-in default.
# One name per line; '#' starts a comment. Runtime-filtered to existing procs.
extra_targets() {
  if [ -s "$TARGETS_CONF" ]; then
    sed 's/#.*//' "$TARGETS_CONF" 2>/dev/null | tr -s '[:space:]' '\n' | grep -v '^$'
  else
    printf '%s\n' $DEFAULT_EXTRA_TARGETS
  fi
}

get_logd_pid() {
  pidof logd 2>/dev/null | awk '{print $1}'
}

is_frozen() {
  [ -f "$FREEZEFILE" ] && [ "$(cat "$FREEZEFILE" 2>/dev/null)" = "1" ]
}

logd_is_frozen() {
  local pid
  pid=$(get_logd_pid)
  [ -z "$pid" ] && return 1
  is_frozen && grep -qw "$pid" "$CG/cgroup.procs" 2>/dev/null
}

# All PIDs to freeze: logd first, then any existing extra targets.
collect_target_pids() {
  local p t
  p=$(get_logd_pid)
  [ -n "$p" ] && echo "$p"
  for t in $(extra_targets); do
    [ "$t" = logd ] && continue
    for p in $(pidof "$t" 2>/dev/null); do
      echo "$p"
    done
  done
}

# Freeze logd + all existing extra log/diag targets in one cgroup. Idempotent.
# Keeps sockets alive so LSPosed won't restart logd.
freeze_targets() {
  local p
  [ -n "$(get_logd_pid)" ] || return 1
  mkdir -p "$CG" 2>/dev/null || return 1
  echo 0 > "$FREEZEFILE" 2>/dev/null
  # Move any stale pid back to root before re-populating.
  for p in $(cat "$CG/cgroup.procs" 2>/dev/null); do
    echo "$p" > /sys/fs/cgroup/cgroup.procs 2>/dev/null
  done
  for p in $(collect_target_pids); do
    echo "$p" > "$CG/cgroup.procs" 2>/dev/null
  done
  echo 1 > "$FREEZEFILE" 2>/dev/null || return 1
  [ "$(cat "$FREEZEFILE" 2>/dev/null)" = "1" ] || return 1
  return 0
}

# Unfreeze everything and remove our cgroup (reversible).
unfreeze_targets() {
  local p
  [ -f "$FREEZEFILE" ] && echo 0 > "$FREEZEFILE" 2>/dev/null
  for p in $(cat "$CG/cgroup.procs" 2>/dev/null); do
    echo "$p" > /sys/fs/cgroup/cgroup.procs 2>/dev/null
  done
  rmdir "$CG" 2>/dev/null
  return 0
}

# Count how many currently-present extra targets are actually frozen.
frozen_extra_count() {
  local t p n=0
  [ -f "$CG/cgroup.procs" ] || { echo 0; return; }
  for t in $(extra_targets); do
    [ "$t" = logd ] && continue
    for p in $(pidof "$t" 2>/dev/null); do
      grep -qw "$p" "$CG/cgroup.procs" 2>/dev/null && n=$((n + 1))
    done
  done
  echo "$n"
}

# Names of present extra targets (for WebUI display).
present_extra_targets() {
  local t
  for t in $(extra_targets); do
    [ "$t" = logd ] && continue
    pidof "$t" >/dev/null 2>&1 && printf '%s ' "$t"
  done
}

# Backwards-compatible names used by service.sh / webui.sh / guard.sh.
freeze_logd() { freeze_targets; }
unfreeze_logd() { unfreeze_targets; }

# Ensure logd exists (only used when user enables logging / uninstalls).
start_logd() {
  local i=0
  while [ "$i" -lt 3 ]; do
    su -c "start logd" >/dev/null 2>&1 || start logd >/dev/null 2>&1
    sleep 0.5
    pidof logd >/dev/null 2>&1 && return 0
    i=$((i + 1))
  done
  return 1
}

# ---------- atomic single-instance lock (v4.2, from HyperOS full-log module) ----------
# mkdir is atomic: only one caller can create the lock dir. Robust against
# pid reuse, unlike a pid file + cmdline grep. Stores the owner pid for cleanup.
lock_acquire() {
  local d=$1 p
  if mkdir "$d" 2>/dev/null; then
    echo $$ > "$d/pid" 2>/dev/null
    return 0
  fi
  # Lock exists: if owner is still alive, someone holds it.
  p=$(cat "$d/pid" 2>/dev/null)
  if [ -n "$p" ] && [ -d "/proc/$p" ]; then
    return 1
  fi
  # Stale lock (dead owner): remove and retry.
  rm -rf "$d" 2>/dev/null
  mkdir "$d" 2>/dev/null || return 1
  echo $$ > "$d/pid" 2>/dev/null
  return 0
}

lock_release() {
  rm -rf "$1" 2>/dev/null
}

# ---------- Scene daemon helpers (v4.1) ----------
# Scene package / daemon names. Scene's own up.sh restarts scene-daemon with
# the correct port and SELinux context; we reuse it instead of killing blindly.
SCENE_PKG=com.omarea.vtools
SCENE_DAEMON=scene-daemon
SCENE_UP=/data/data/com.omarea.vtools/files/up.sh
GUARD_PID="$MODDIR/guard.pid"
GUARD_CONF="$MODDIR/guard.conf"
GUARD_LOG="$MODDIR/guard.log"

scene_installed() {
  pm list packages 2>/dev/null | grep -q "$SCENE_PKG"
}

scene_daemon_count() {
  pidof "$SCENE_DAEMON" 2>/dev/null | wc -w
}

# Is the daemon guard enabled? default on, user can write "off" to GUARD_CONF.
guard_enabled() {
  local v
  v=$(cat "$GUARD_CONF" 2>/dev/null | tr -d ' \n\r' | tr 'A-Z' 'a-z')
  [ -z "$v" ] && return 0
  case "$v" in
    off|0|no|false) return 1 ;;
    *) return 0 ;;
  esac
}

# Stop the daemon guard loop. Kills the resident guard (foreground exec in
# service.sh keeps its pid in GUARD_PID) and clears its atomic lock dir.
stop_guard() {
  local pid
  if [ -f "$GUARD_PID" ]; then
    pid=$(cat "$GUARD_PID" 2>/dev/null)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
    rm -f "$GUARD_PID"
  fi
  rm -rf "$MODDIR/.guard.lock" 2>/dev/null
  return 0
}

# Start the low-frequency daemon guard (idempotent).
start_guard() {
  local pid
  guard_enabled || return 0
  [ -f "$MODDIR/guard.sh" ] || return 1
  chmod 0755 "$MODDIR/guard.sh" 2>/dev/null
  if [ -f "$GUARD_PID" ]; then
    pid=$(cat "$GUARD_PID" 2>/dev/null)
    if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
      grep -q "guard.sh" "/proc/$pid/cmdline" 2>/dev/null && return 0
    fi
  fi
  nohup sh "$MODDIR/guard.sh" >/dev/null 2>&1 &
  echo $! > "$GUARD_PID"
  return 0
}

# Restart scene-daemon via Scene's own up.sh. Returns 0 if it came back.
restart_scene_daemon() {
  local i=0
  [ -f "$SCENE_UP" ] || return 1
  chmod 0755 "$SCENE_UP" 2>/dev/null
  sh "$SCENE_UP" >/dev/null 2>&1
  i=0
  while [ "$i" -lt 10 ]; do
    [ "$(scene_daemon_count)" -ge 1 ] && return 0
    sleep 1
    i=$((i + 1))
  done
  return 1
}

# Wait (bounded) for scene-daemon to be present before freezing logd.
# Returns 0 if ready / Scene not installed, 1 if Scene installed but timed out.
wait_scene_daemon() {
  local i=0 max=${1:-180}
  scene_installed || return 0
  [ "$(scene_daemon_count)" -ge 1 ] && return 0
  while [ "$i" -lt "$max" ]; do
    sleep 1
    [ "$(scene_daemon_count)" -ge 1 ] && return 0
    i=$((i + 1))
  done
  return 1
}

