#!/system/bin/sh
SKIPUNZIP=0

MODDIR=$MODPATH
. "$MODPATH/common.sh"

ui_print "- Disable Logd Enhanced v4.2 (multi-target cgroup freeze + Scene guard)"

set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/webui.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/guard.sh" 0 0 0755
set_perm "$MODPATH/common.sh" 0 0 0644
set_perm "$MODPATH/targets.conf" 0 0 0644
# webroot permissions/SELinux are handled by KernelSU/APatch — do not touch them here.

ui_print "- Backing up current log properties"
backup_props

echo disabled > "$MODPATH/state"

ui_print "- Applying log suppression"
apply_log_props
trim_logs
# v4.0: freeze logd if running (post-fs-data may be before logd starts;
# service.sh handles the boot-time freeze reliably after logd appears).
pid=$(get_logd_pid)
[ -n "$pid" ] && freeze_logd

ui_print "- logd will be frozen on boot; use the module action/WebUI to toggle"
