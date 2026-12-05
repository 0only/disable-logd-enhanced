#!/system/bin/sh
# Magisk module action button: delegate to the idempotent WebUI backend.
MODDIR=${0%/*}
exec sh "$MODDIR/webui.sh" toggle
