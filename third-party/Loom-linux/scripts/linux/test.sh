#!/bin/sh
set -eu
exec "$(dirname "$0")/run.sh" 'Xvfb :99 -screen 0 1280x1024x24 >/dev/null 2>&1 & swift build --scratch-path /build/debug-tree --build-tests && GDK_BACKEND=x11 DISPLAY=:99 swift test --scratch-path /build/debug-tree --skip-build && GDK_SCALE=2 GDK_BACKEND=x11 DISPLAY=:99 swift test --scratch-path /build/debug-tree --skip-build --filter LoomUILinuxTests.WindowTests'
