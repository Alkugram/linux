#!/bin/sh
# Takes a headless shot of the app under Xvfb. Run through run.sh: scripts/linux/shot.sh out.png [alkugram options]
set -u
out=$1; shift
pgrep Xvfb >/dev/null || (Xvfb :9 -screen 0 1600x1200x24 >/dev/null 2>&1 &)
sleep 0.5
cd /tmp && DISPLAY=:9 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 timeout 90 "${ALKUGRAM_SCRATCH:-/build/debug}/debug/alkugram" --shot "$out" "$@" 2>&1 | grep -v "libEGL"
