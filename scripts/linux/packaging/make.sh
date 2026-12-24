#!/bin/sh
# Packs the release build into /app/dist. Runs in the packaging container: scripts/linux/package.sh pack
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
here=$root/scripts/linux/packaging
id=org.alkugram.AlkuGram
build=$ALKUGRAM_SCRATCH/release
dist=$root/dist
version=$(sed -n '/enum AlkuGramVersion/,/}/s/.*string = "\(.*\)".*/\1/p' "$root/Sources/AlkuCore/Account.swift")
arch=$(dpkg --print-architecture)
machine=$(uname -m)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 022

# The masked keys (package.sh with ALKUGRAM_WITH_KEYS=1), beside the program.
bring_keys() { # tree
  [ ! -f /run/alkugram.keys ] || install -m 644 /run/alkugram.keys "$1/lib/alkugram/alkugram.keys"
}

# The licences of what is shipped: AlkuGram's own, and the Debian copyright files of the bundled libraries.
copyright() { # tree
  doc=$1/share/doc/alkugram
  mkdir -p "$doc/licenses"
  cp "$here/copyright" "$doc/copyright"
  for so in "$1"/lib/alkugram/*.so*; do
    name=$(basename "$so")
    source=$(ldconfig -p | awk -v n="$name" '$1 == n { print $NF; exit }')
    [ -n "$source" ] || continue
    package=$(dpkg -S "$source" "$(readlink -f "$source")" 2>/dev/null | head -1 | cut -d: -f1)
    [ -n "$package" ] && cp -L "/usr/share/doc/$package/copyright" "$doc/licenses/$package" || true
  done
  [ ! -d "$1/share/fonts/inter" ] || cp -L /usr/share/doc/fonts-inter/copyright "$doc/licenses/fonts-inter"
  cp "$root/Sources/AlkuLoom/Math/LICENSE-latinmodern-math" "$doc/licenses/latinmodern-math"
  rmdir "$doc/licenses" 2>/dev/null || true
}

# Nothing private may be packed: no credentials, settings or account data, no path of the user's home.
audit() { # tree
  bad=$(find "$1" \( -name api.json -o -name client-key -o -name settings.json -o -name account.json -o -name 'td*.binlog' -o -name '*.sqlite*' \
        -o -name .DS_Store -o -name '.env' -o -name '*.secret' -o -name accounts \) -print)
  [ -z "$bad" ] || { echo "make.sh: private files in the package: $bad" >&2; exit 1; }
  bad=$(grep -rhoaE '(/Users|/home)/[A-Za-z0-9_.-]+(/Pictures/)?|/root/\.config' "$1" | sort -u \
    | grep -vxE '/home/build-user|/home/user/Pictures/' || true) # swift.org's builder; the example paths of the MCP tools
  [ -z "$bad" ] || { echo "make.sh: home paths in: $bad" >&2; exit 1; }
  # Every library must resolve, and only from the package or the system folders.
  unset LD_LIBRARY_PATH
  for file in "$1"/lib/alkugram/alkugram "$1"/lib/alkugram/*.so*; do
    if ldd "$file" | grep -E 'not found|/build/|/usr/lib/swift'; then echo "make.sh: $file has libraries outside the package" >&2; exit 1; fi
  done
}

calls=/build/calls-engine/$machine/lib/libalkucalls.so
if [ -e "$calls" ]; then calls="--calls $calls"; else calls=; echo "make.sh: no call engine (scripts/linux/build-calls.sh): these packages cannot make calls" >&2; fi

echo "== deb"
deb=$work/deb
"$root/scripts/linux/stage.sh" --build "$build" --prefix "$deb/usr" --exec alkugram --strip $calls
bring_keys "$deb/usr"
( copyright "$deb/usr" )
( audit "$deb/usr" )
desktop-file-validate "$deb/usr/share/applications/$id.desktop"
# Warnings are shown (there is no homepage to name yet), errors stop.
appstreamcli validate --no-net "$deb/usr/share/metainfo/$id.metainfo.xml" > "$work/appstream" 2>&1 || true
grep '^[EW]:' "$work/appstream" || true
! grep -q '^E:' "$work/appstream" || exit 1
mkdir -p "$work/shlib/debian" "$deb/DEBIAN"
printf 'Source: alkugram\n\nPackage: alkugram\nArchitecture: any\n' > "$work/shlib/debian/control"
# -l: the libraries inside the package; they belong to no Debian package and need no dependency.
( cd "$work/shlib" && dpkg-shlibdeps -O --ignore-missing-info -l"$deb/usr/lib/alkugram" \
    -e"$deb/usr/lib/alkugram/alkugram" $(for so in "$deb"/usr/lib/alkugram/*.so*; do printf ' -e%s' "$so"; done) \
    > "$work/depends" 2> "$work/shlibdeps.log" ) || { cat "$work/shlibdeps.log" >&2; exit 1; }
grep -vE "cannot determine CC|can't extract name and version|diversion|should already be installed" "$work/shlibdeps.log" | head -20 || true
depends=$(sed -n 's/^shlibs:Depends=//p' "$work/depends")
[ -n "$depends" ] || { echo "make.sh: dpkg-shlibdeps found nothing" >&2; exit 1; }
# libwebp7 is opened by name (MediaVisual.swift), the interface is laid out for Inter, Foundation reads tzdata.
cat > "$deb/DEBIAN/control" <<CONTROL
Package: alkugram
Version: $version
Architecture: $arch
Maintainer: AlkuGram <noreply@alkugram.invalid>
Installed-Size: $(du -sk --apparent-size "$deb/usr" | cut -f1)
Depends: $depends, libwebp7, fonts-inter, tzdata, hicolor-icon-theme
Recommends: libwebkitgtk-6.0-4, libenchant-2-2, libcurl4t64 | libcurl4, fonts-noto-color-emoji, fonts-dejavu-core, xdg-utils, dbus-bin, ca-certificates
Suggests: hunspell-en-us, hunspell-ru
Section: net
Priority: optional
Description: Telegram client that looks like AlkuGram for macOS
 AlkuGram is an unofficial Telegram client for Linux. Its interface is drawn
 from the documents of AlkuGram for macOS; TDLib handles the network and
 storage. TDLib and the Swift runtime are included.
 .
 It needs API credentials from my.telegram.org in ~/.config/AlkuGram/api.json.
CONTROL
# AppArmor's profile goes into place only where AppArmor knows its rules (4.0), and leaves with the package.
install -Dm644 "$here/apparmor" "$deb/usr/share/alkugram/apparmor"
cat > "$deb/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ] && [ -e /etc/apparmor.d/abi/4.0 ]; then
  cp /usr/share/alkugram/apparmor /etc/apparmor.d/alkugram
  if [ -d /sys/kernel/security/apparmor ] && command -v apparmor_parser >/dev/null; then
    apparmor_parser -r -T -W /etc/apparmor.d/alkugram || true
  fi
fi
POSTINST
cat > "$deb/DEBIAN/prerm" <<'PRERM'
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -e /etc/apparmor.d/alkugram ]; then
  if [ -d /sys/kernel/security/apparmor ] && command -v apparmor_parser >/dev/null; then
    apparmor_parser -R /etc/apparmor.d/alkugram || true
  fi
  rm -f /etc/apparmor.d/alkugram /var/cache/apparmor/*/alkugram
fi
PRERM
chmod 755 "$deb/DEBIAN/postinst" "$deb/DEBIAN/prerm"
( cd "$deb" && find usr -type f -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums )
rm -f "$dist"/alkugram_*_"$arch".deb
dpkg-deb --root-owner-group -Zxz --build "$deb" "$dist/alkugram_${version}_$arch.deb"

echo "== tar.gz"
name=alkugram-$version-linux-$machine
tree=$work/$name
"$root/scripts/linux/stage.sh" --build "$build" --prefix "$tree" --exec alkugram --strip --bundle-media $calls
bring_keys "$tree"
( copyright "$tree" )
( audit "$tree" )
cp "$root/LICENSE" "$tree/LICENSE"
# The newest glibc symbol anything in the package asks for.
glibc=$(for file in "$tree"/lib/alkugram/alkugram "$tree"/lib/alkugram/*.so*; do objdump -T "$file"; done |
  grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -1 | cut -d_ -f2)
sed "s|@VERSION@|$version|g; s|@MACHINE@|$machine|g; s|@GLIBC@|$glibc|g" "$here/README.tarball" > "$tree/README"
rm -f "$dist"/alkugram-*-linux-"$machine".tar.gz
tar -C "$work" --owner=0 --group=0 --numeric-owner --sort=name --mtime="@$SOURCE_DATE_EPOCH" -czf "$dist/$name.tar.gz" "$name"

echo "== AppDir"
# The layout appimagetool expects. Not packed: appimagetool and the AppImage runtime are not in the distribution.
appdir=$dist/AlkuGram.AppDir
rm -rf "$appdir"
mkdir -p "$appdir"
cp -a "$tree" "$appdir/usr"
rm "$appdir/usr/README"
ln -s usr/bin/alkugram "$appdir/AppRun"
cp "$tree/share/applications/$id.desktop" "$appdir/$id.desktop"
sed -i '/^TryExec=/d' "$appdir/$id.desktop" "$appdir/usr/share/applications/$id.desktop"
cp "$tree/share/icons/hicolor/256x256/apps/$id.png" "$appdir/$id.png"
ln -s "$id.png" "$appdir/.DirIcon"
mv "$appdir/usr/share/metainfo/$id.metainfo.xml" "$appdir/usr/share/metainfo/$id.appdata.xml"

echo "== done (needs glibc $glibc or newer)"
dpkg-deb -f "$dist/alkugram_${version}_$arch.deb" Depends
( cd "$dist" && ls -l *.deb *.tar.gz && du -sh AlkuGram.AppDir )
