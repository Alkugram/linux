#!/bin/sh
# Puts a built AlkuGram into an install tree. Used by install-local.sh, packaging/make.sh (deb, tarball, AppDir) and
# the Flatpak manifest, so they all ship the same files:
#   $PREFIX/lib/alkugram/   the binary, the plugins' host, its resource bundles, and the shared libraries no distribution has:
#                           TDLib and the Swift runtime (with --bundle-media also FFmpeg, rlottie and what they need,
#                           and the Inter font in share/fonts)
#   $PREFIX/bin/alkugram    a link to the binary, or with --launcher a script that sets LD_LIBRARY_PATH
#   $PREFIX/share/          desktop file, icons (the Mac's app icon), AppStream metainfo
#
#   scripts/linux/stage.sh --build DIR --prefix DIR [--exec PATH] [--launcher] [--strip] [--bundle-media] [--calls FILE]
#
# --calls is the call engine, libalkucalls.so (build-calls.sh); without it the app runs and cannot make calls.
# --exec is the Exec= of the desktop file (default: alkugram). Without --launcher the libraries are found through
# RUNPATH=$ORIGIN, which needs patchelf; nothing then leaks into the programs the app starts (xdg-open).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
id=org.alkugram.AlkuGram
build= prefix= exec=alkugram launcher= strip= media= calls=
while [ $# -gt 0 ]; do
  case $1 in
    --build) build=$2; shift 2 ;;
    --prefix) prefix=$2; shift 2 ;;
    --exec) exec=$2; shift 2 ;;
    --launcher) launcher=1; shift ;;
    --strip) strip=1; shift ;;
    --bundle-media) media=1; shift ;;
    --calls) calls=$2; shift 2 ;;
    *) echo "stage.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
[ -n "$build" ] && [ -n "$prefix" ] || { echo "usage: $0 --build DIR --prefix DIR [--exec PATH] [--launcher] [--strip] [--bundle-media] [--calls FILE]" >&2; exit 2; }
[ -x "$build/alkugram" ] || { echo "no $build/alkugram: build first (scripts/linux/build.sh)" >&2; exit 1; }
[ -n "$launcher" ] || command -v patchelf >/dev/null || { echo "stage.sh: patchelf is needed without --launcher" >&2; exit 1; }
lib=$prefix/lib/alkugram
rm -rf "$lib"
mkdir -p "$lib" "$prefix/bin" "$prefix/share/applications" "$prefix/share/metainfo"
cp "$build/alkugram" "$lib/alkugram"
# The process each plugin runs in (docs/plugins.md); it needs nothing the client does not.
cp "$build/alkugram-plugin-host" "$lib/alkugram-plugin-host"
[ -z "$calls" ] || cp -L "$calls" "$lib/libalkucalls.so" # opened at run time, beside the binary

# SwiftPM's resource bundles (.resources, or .bundle with the Swift Build system) sit beside the binary, where
# Bundle.module looks. Only the app's own and those of the targets it links, not the tests'.
for bundle in "$build"/*.resources "$build"/*.bundle; do
  [ -d "$bundle" ] || continue
  case $(basename "$bundle") in *Tests.*) continue ;; esac
  cp -R "$bundle" "$lib/"
done

libraries() { ldd "$1" | awk '/=> \// { print $1, $3 }'; }
missing=$(ldd "$build/alkugram" | grep 'not found' || true)
[ -z "$missing" ] || { echo "stage.sh: unresolved libraries: $missing" >&2; exit 1; }

# TDLib and the Swift runtime.
libraries "$build/alkugram" | while read -r name path; do
  case $path in
    */swift/*|*/tdlib/*|*libtdjson*|*libswift*|*libFoundation*|*libdispatch*|*libBlocksRuntime*|*lib_FoundationICU*) cp -L "$path" "$lib/$name" ;;
  esac
done

# For systems with other FFmpeg/rlottie versions: everything the binary and TDLib need, followed library by library,
# except what has to come from the desktop: the C/C++ runtime; GTK and the libraries it shares state or types with
# (two copies in one process would break it); clients of drivers, X, Wayland and the sound server; OpenSSL 3, whose
# security updates the distribution brings. What only those need is not followed either.
if [ -n "$media" ]; then
  work=$(mktemp -d)
  { libraries "$build/alkugram"; [ -z "$calls" ] || libraries "$calls"; } > "$work/paths"
  needed() { objdump -p "$1" | awk '$1 == "NEEDED" { print $2 }'; }
  for file in "$lib/alkugram" "$lib"/*.so*; do needed "$file"; done | sort -u > "$work/next"
  : > "$work/seen"
  while [ -s "$work/next" ]; do
    : > "$work/found"
    while read -r name; do
      echo "$name" >> "$work/seen"
      case $name in
        ld-linux*|libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|libutil.so*|libstdc++.so*|libgcc_s.so*) continue ;;
        libgtk-*|libgdk*|libglib-*|libgobject-*|libgio-*|libgmodule-*|libffi.so*|libcairo*|libpango*|libharfbuzz*) continue ;;
        libfontconfig*|libfreetype*|libgraphene*|libepoxy*|libpng16*|libz.so*|libexpat*) continue ;;
        libpulse*|libasound*|libdbus-1*|libsystemd*|libudev*|libssl.so*|libcrypto.so*) continue ;;
        libGL*|libEGL*|libgbm*|libdrm*|libvulkan*|libX*|libxcb*|libxkbcommon*|libwayland*) continue ;;
      esac
      if [ ! -e "$lib/$name" ]; then
        path=$(awk -v n="$name" '$1 == n { print $2; exit }' "$work/paths")
        [ -n "$path" ] || { echo "stage.sh: $name not found" >&2; exit 1; }
        cp -L "$path" "$lib/$name"
      fi
      needed "$lib/$name" >> "$work/found"
    done < "$work/next"
    sort -u "$work/found" | grep -vxF -f "$work/seen" > "$work/next" || true
  done
  rm -rf "$work"
  # The font the interface is laid out for (OFL), for systems without it.
  if [ -d /usr/share/fonts/opentype/inter ]; then
    mkdir -p "$prefix/share/fonts"
    cp -RL /usr/share/fonts/opentype/inter "$prefix/share/fonts/inter"
  fi
  # Opened by name at run time (MediaVisual.swift).
  [ -e "$lib/libwebp.so.7" ] || { echo "stage.sh: libwebp.so.7 is not bundled" >&2; exit 1; }
fi

chmod 755 "$lib/alkugram" "$lib/alkugram-plugin-host"
find "$lib" -maxdepth 1 -name '*.so*' -exec chmod 644 {} +
if [ -n "$strip" ]; then
  strip --strip-unneeded "$lib/alkugram" "$lib/alkugram-plugin-host"
  find "$lib" -maxdepth 1 -name '*.so*' -exec strip --strip-unneeded {} +
fi
if [ -z "$launcher" ]; then
  # Also drops the build container's paths (/build/tdlib/…, /usr/lib/swift/linux).
  for file in "$lib/alkugram" "$lib/alkugram-plugin-host" "$lib"/*.so*; do patchelf --set-rpath '$ORIGIN' "$file"; done
  ln -sfn ../lib/alkugram/alkugram "$prefix/bin/alkugram"
else
  rm -f "$prefix/bin/alkugram"
  cat > "$prefix/bin/alkugram" <<LAUNCHER
#!/bin/sh
# AlkuGram for Linux (installed by scripts/linux/install-local.sh)
LD_LIBRARY_PATH="$lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" exec "$lib/alkugram" "\$@"
LAUNCHER
  chmod 755 "$prefix/bin/alkugram"
fi

sed "s|@EXEC@|$exec|g" "$root/scripts/linux/$id.desktop" > "$prefix/share/applications/$id.desktop"
version=$(sed -n '/enum AlkuGramVersion/,/}/s/.*string = "\(.*\)".*/\1/p' "$root/Sources/AlkuCore/Account.swift")
[ -n "$version" ] || { echo "stage.sh: no version in Account.swift" >&2; exit 1; }
date=$(date -u -d "@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y-%m-%d)
sed "s|@VERSION@|$version|g; s|@DATE@|$date|g" "$root/scripts/linux/$id.metainfo.xml" > "$prefix/share/metainfo/$id.metainfo.xml"
for png in "$root"/Sources/AlkuLoom/Linux/icons/hicolor/*/apps/$id.png; do
  size=$(basename "$(dirname "$(dirname "$png")")")
  mkdir -p "$prefix/share/icons/hicolor/$size/apps"
  cp "$png" "$prefix/share/icons/hicolor/$size/apps/$id.png"
done
