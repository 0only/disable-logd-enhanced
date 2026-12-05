#!/system/bin/sh
# Restore props, stop the guard, unfreeze logd and clean up the cgroup.
MODDIR=${0%/*}
. "$MODDIR/common.sh"

stop_guard
unfreeze_logd
restore_log_props
start_logd
sleep 2

# v4.2: clear the atomic lock dirs left by the guard.
rm -rf "$MODDIR/.guard.lock" 2>/dev/null

rm -f "$MODDIR/state" "$MODDIR/backup.props" "$MODDIR/backup.sysctl" \
      "$MODDIR/guard.pid" "$MODDIR/guard.status" "$MODDIR/guard.conf" \
      "$MODDIR/boot_note" "$MODDIR/frozen_at"
# v4.2: remove a pending update copy so uninstall survives "flashed but not
# yet rebooted" (from the HyperOS full-log module). No-op if absent.
rm -rf /data/adb/modules_update/disable_logd_enhanced 2>/dev/null
exit 0
