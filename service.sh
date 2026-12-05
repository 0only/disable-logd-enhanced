#!/system/bin/sh
# v4.2: freeze logd + extra log/diag daemons via cgroup v2, but ONLY after
# Scene's daemon is ready. v4.0 froze logd too early; scene-daemon reads logcat
# during init, got stuck on the frozen socket, and Scene respawned 241 daemons
# (device-id timeout). Sockets stay alive so LSPosed cannot restart logd.
# Extra targets come from targets.conf; present ones are auto-selected.
MODULE_VERSION=4.2
MODDIR=${0%/*}
. "$MODDIR/common.sh"

state=$(cat "$MODDIR/state" 2>/dev/null)
[ "$state" = "enabled" ] && exit 0

apply_log_props
trim_logs

# Wait for boot to complete first (Scene daemon starts after boot).
i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
  [ "$i" -ge 150 ] && break    # 150 * 2s = 300s cap
  sleep 2
  i=$((i + 1))
done

# Wait for logd to appear, but do NOT freeze yet.
i=0
while [ -z "$(get_logd_pid)" ]; do
  [ "$i" -ge 45 ] && break     # 45 * 2s = 90s cap
  sleep 2
  i=$((i + 1))
done

# v4.1 core: if Scene is installed, wait for its daemon BEFORE freezing.
# This is the single change that fixes the "无法获取设备标识" conflict.
wait_scene_daemon 180 || echo "scene daemon not ready in 180s; freezing anyway" > "$MODDIR/boot_note"

freeze_logd
echo "$(date +%s)" > "$MODDIR/frozen_at"

# v4.1.1: run the low-frequency guard in the FOREGROUND (exec) so KernelSU
# does not reap it. A nohup/setsid background child gets killed when the
# service script exits; exec keeps this service process alive as the guard.
# If the guard is turned off, guard.sh exits immediately and service.sh ends.
if guard_enabled; then
  exec sh "$MODDIR/guard.sh"
fi
exit 0
