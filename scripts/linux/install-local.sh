#!/bin/sh
# Installs a built AlkuGram for Linux for the current user, under ~/.local (or $PREFIX):
#   $PREFIX/lib/alkugram/       the binary, its resource bundles, TDLib and the Swift runtime libraries it uses
#   $PREFIX/bin/alkugram        a launcher that finds those libraries
#   $PREFIX/share/applications/org.alkugram.AlkuGram.desktop
#   $PREFIX/share/icons/hicolor/<N>x<N>/apps/org.alkugram.AlkuGram.png   (the Mac's app icon)
#   $PREFIX/share/metainfo/org.alkugram.AlkuGram.metainfo.xml
# The files come from scripts/linux/stage.sh, which the packages use too.
#
#   scripts/linux/install-local.sh [--build DIR] [--uninstall]
#
# DIR is the build products folder (default: $ALKUGRAM_SCRATCH/debug, or .build/debug). Nothing outside $PREFIX is
# touched; the desktop's menu and icon caches are refreshed when their tools are there.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
prefix=${PREFIX:-$HOME/.local}
build=${ALKUGRAM_SCRATCH:+$ALKUGRAM_SCRATCH/debug}
build=${build:-$root/.build/debug}
uninstall=
while [ $# -gt 0 ]; do
  case $1 in
    --build) build=$2; shift 2 ;;
    --uninstall) uninstall=1; shift ;;
    *) echo "usage: $0 [--build DIR] [--uninstall]" >&2; exit 2 ;;
  esac
done
id=org.alkugram.AlkuGram
lib=$prefix/lib/alkugram
apps=$prefix/share/applications
icons=$prefix/share/icons/hicolor

refresh() {
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q "$apps" || true
  command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f "$icons" 2>/dev/null || true
}

if [ -n "$uninstall" ]; then
  rm -rf "$lib"
  rm -f "$prefix/bin/alkugram" "$apps/$id.desktop" "$prefix/share/metainfo/$id.metainfo.xml"
  find "$icons" -name "$id.png" -delete 2>/dev/null || true
  refresh
  echo "removed AlkuGram from $prefix"
  exit 0
fi

# The same files the packages carry (scripts/linux/stage.sh), with a launcher instead of patchelf.
"$root/scripts/linux/stage.sh" --build "$build" --prefix "$prefix" --exec "$prefix/bin/alkugram" --launcher
refresh
echo "installed AlkuGram into $prefix: $prefix/bin/alkugram, $apps/$id.desktop, icons in $icons"
