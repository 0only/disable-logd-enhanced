#!/usr/bin/env python3
"""Build the flashable module zip from the source tree.

Run from the repository root:
    python build.py

Produces: DisableLogd_Enhanced_v4.2.zip
"""
import os
import zipfile

BASE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(BASE, "DisableLogd_Enhanced_v4.2.zip")

# Only these files are shipped in the module zip.
FILES = [
    "META-INF/com/google/android/update-binary",
    "META-INF/com/google/android/updater-script",
    "module.prop",
    "customize.sh",
    "common.sh",
    "post-fs-data.sh",
    "service.sh",
    "action.sh",
    "webui.sh",
    "guard.sh",
    "targets.conf",
    "uninstall.sh",
    "webroot/index.html",
]

with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
    for rel in FILES:
        path = os.path.join(BASE, rel.replace("/", os.sep))
        with open(path, "rb") as f:
            data = f.read()
        info = zipfile.ZipInfo(rel.replace(os.sep, "/"))
        info.compress_type = zipfile.ZIP_DEFLATED
        # .sh and update-binary need exec permission (0755), others 0644.
        mode = 0o755 if (rel.endswith(".sh") or rel.endswith("update-binary")) else 0o644
        info.external_attr = (mode & 0xFFFF) << 16
        info.create_system = 3
        z.writestr(info, data)

print("Built:", OUT)
print("Size :", os.path.getsize(OUT), "bytes")
