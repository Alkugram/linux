#!/bin/sh
# Puts the masked keys of this computer's ~/.config/AlkuGram into packages that were built elsewhere without them, so the
# keys never have to be on the building computer. Works for packages of any architecture.
#
#   scripts/linux/packaging/add-keys.sh FOLDER     (the folder's *.deb and *.tar.gz; the results go to dist/)
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
from=$(cd "$1" && pwd)
image=alkugram-linux:$(cksum < "$root/scripts/linux/Dockerfile" | cut -d" " -f1)
private=$(mktemp -d)
trap 'rm -rf "$private"' EXIT
"$root/scripts/linux/packaging/keys.py" write "$private/alkugram.keys"
mkdir "$private/out"
${ALKUGRAM_CONTAINER:-docker} run --rm --network none -v "$from":/from:ro -v "$private":/private "$image" sh -euc '
work=$(mktemp -d); umask 022
for deb in /from/*.deb; do
  dpkg-deb -R "$deb" "$work/deb"
  [ ! -e "$work/deb/usr/lib/alkugram/alkugram.keys" ] || { echo "$deb has keys already" >&2; exit 1; }
  install -m 644 /private/alkugram.keys "$work/deb/usr/lib/alkugram/alkugram.keys"
  ( cd "$work/deb" && find usr -type f -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums )
  dpkg-deb --root-owner-group -Zxz --build "$work/deb" "/private/out/$(basename "$deb")"
  rm -rf "$work/deb"
done
for tar in /from/*.tar.gz; do
  mkdir "$work/tar"; tar -C "$work/tar" -xzf "$tar"; name=$(ls "$work/tar")
  time=$(stat -c %Y "$work/tar/$name")
  install -m 644 /private/alkugram.keys "$work/tar/$name/lib/alkugram/alkugram.keys"
  tar -C "$work/tar" --owner=0 --group=0 --numeric-owner --sort=name --mtime="@$time" -czf "/private/out/$(basename "$tar")" "$name"
  mkdir -p /private/check; cp -a "$work/tar/$name" /private/check/; rm -rf "$work/tar"
done'
"$root/scripts/linux/packaging/keys.py" check "$private/check"
mkdir -p "$root/dist"
mv "$private"/out/* "$root/dist/"
