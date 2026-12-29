#!/bin/bash
# make-deb.sh PACKAGE_FOLDER VERSION OUTPUT_FOLDER : a .deb from the folder tools/package-app/package.py made. Runs in the build image
# (dpkg-shlibdeps names the packages of Ubuntu 22.04, whose names later versions still provide).
set -euo pipefail
from=$(realpath "$1") version=$2 out=$(realpath "$3")
arch=$(dpkg --print-architecture) work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
deb=$work/deb lib=$work/deb/usr/lib/alkugram
umask 022; mkdir -p "$lib" "$deb/DEBIAN" "$deb/usr/bin" "$deb/usr/share/applications" "$deb/usr/share/doc/alkugram" "$work/shlib/debian"
cp -a "$from/." "$lib/"; chmod -R u+w,go-w,a+rX "$deb"
rm -f "$lib/add-to-menu" "$lib/uninstall" "$lib/package-files"
for size in 16 32 64 128 256 512; do
  icon=$(dirname "$0")/../../Telegram-Mac/Assets.xcassets/AppIcon.appiconset/Logo_$size.png
  [ -f "$icon" ] && install -Dm644 "$icon" "$deb/usr/share/icons/hicolor/${size}x$size/apps/alkugram.png"
done
sed 's#^Exec=Telegram#Exec=/usr/bin/alkugram#; /^Categories=/a MimeType=x-scheme-handler/tg;' "$lib/alkugram.desktop" > "$deb/usr/share/applications/alkugram.desktop"
rm -f "$lib/alkugram.desktop"
ln -s ../lib/alkugram/Telegram "$deb/usr/bin/alkugram"
find "$lib" -maxdepth 2 -name 'LICENSE*' | sort | while read -r file; do echo "== $(basename "$file")"; cat "$file"; echo; done > "$deb/usr/share/doc/alkugram/copyright"
printf 'Source: alkugram\n\nPackage: alkugram\nArchitecture: any\n' > "$work/shlib/debian/control"
mapfile -t programs < <(find "$lib" -type f \( -perm -u+x -o -name '*.so*' \) -exec sh -c 'head -c4 "$1" | grep -q ELF' _ {} \; -print)
mapfile -t folders < <(printf '%s\n' "${programs[@]}" | xargs -d '\n' -n1 dirname | sort -u)
( cd "$work/shlib" && dpkg-shlibdeps -O --ignore-missing-info "${folders[@]/#/-l}" "${programs[@]/#/-e}" > "$work/depends" 2> "$work/log" ) || { tail -20 "$work/log" >&2; exit 1; }
# Only the libraries that the folder doesn't bring itself: dpkg-shlibdeps also names the packages of its copies, which later systems lack.
bundled=$(find "$lib" -name '*.so*' -printf '%f\n' | sort -u)
needed=$(for file in "${programs[@]}"; do objdump -p "$file" | awk '$1 == "NEEDED" {print $2}'; done | sort -u | grep -vxF "$bundled" | grep -v '^ld-linux')
packages=$(for name in $needed; do
  found=$({ dpkg-query -S "*/$name" 2>/dev/null || true; } | sed -n '1s/:.*//p'); [ -n "$found" ] || echo "no package has $name" >&2; echo "$found"
done | sort -u)
depends=$(sed -n 's/^shlibs:Depends=//p' "$work/depends" | tr ',' '\n' | sed 's/^ *//' | awk 'NR==FNR {keep[$1]; next} $1 in keep' <(echo "$packages") - | paste -sd, | sed 's/,/, /g'); [ -n "$depends" ]
cat > "$deb/DEBIAN/control" <<CONTROL
Package: alkugram
Version: $version
Architecture: $arch
Maintainer: AlkuGram <noreply@alkugram.invalid>
Installed-Size: $(du -sk --apparent-size "$deb/usr" | cut -f1)
Depends: $depends, libvulkan1, tzdata, fontconfig, hicolor-icon-theme
Recommends: mesa-vulkan-drivers, libwebkit2gtk-4.1-0, bubblewrap, xdg-dbus-proxy, gstreamer1.0-plugins-bad, fonts-noto-core, fonts-noto-color-emoji, xdg-utils, xdg-desktop-portal, ca-certificates
Section: net
Priority: optional
Description: Telegram client with the features of AlkuGram for macOS
 AlkuGram is an unofficial Telegram client for Linux, built from the same
 source as Telegram for macOS and drawn on the video card with Vulkan.
CONTROL
# AppArmor's profile goes into place only where AppArmor knows its rules (4.0), and leaves with the package.
install -Dm644 "$(dirname "$0")/apparmor" "$deb/usr/share/alkugram/apparmor"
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
dpkg-deb --root-owner-group -Zxz --build "$deb" "$out/alkugram_${version}_$arch.deb"
echo "Depends: $depends"
