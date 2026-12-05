#!/system/bin/sh
# Apply ro.* / persist.* overrides as early as possible.
MODDIR=${0%/*}
. "$MODDIR/common.sh"

state=$(cat "$MODDIR/state" 2>/dev/null)
[ "$state" = "enabled" ] && exit 0

apply_log_props
exit 0
