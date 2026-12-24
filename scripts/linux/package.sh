#!/bin/sh
# Builds AlkuGram for Linux in release mode and packs it into dist/ (git-ignored); nothing is published.
#
#   scripts/linux/package.sh [build] [pack] [test]     (all three without arguments)
#
# build  swift build -c release in the container
# pack   dist/alkugram_<version>_<arch>.deb, dist/alkugram-<version>-linux-<machine>.tar.gz and dist/AlkuGram.AppDir
# test   installs, starts and removes them in clean containers of the same distribution (packaging/test.sh)
#
# ALKUGRAM_WITH_KEYS=1 puts the keys of ~/.config/AlkuGram into the packages, masked (packaging/keys.py), as a build for other
# people needs them; without it a package asks for the user's own.
#
# ALKUGRAM_PLATFORM=linux/amd64 packs for another architecture (see run.sh); TDLib must have been built for it with
# scripts/linux/build-tdlib.sh. Unlike run.sh, these containers get neither the user's ~/.config/AlkuGram nor the
# account folders of the build volume, so neither can end up in a package.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
engine=${ALKUGRAM_CONTAINER:-docker}
base=alkugram-linux:$(cksum < "$root/scripts/linux/Dockerfile" | cut -d" " -f1)
tag=alkugram-linux-package:$(cat "$root/scripts/linux/Dockerfile" "$root/scripts/linux/packaging/Dockerfile" | cksum | cut -d" " -f1)
platform= scratch=package
if [ -n "${ALKUGRAM_PLATFORM:-}" ]; then
  platform="--platform $ALKUGRAM_PLATFORM"
  suffix=$(echo "$ALKUGRAM_PLATFORM" | tr / -)
  base=$base-$suffix tag=$tag-$suffix scratch=package-$suffix
fi
$engine image inspect "$base" >/dev/null 2>&1 || $engine build $platform -t "$base" "$root/scripts/linux"
$engine image inspect "$tag" >/dev/null 2>&1 ||
  $engine build $platform -t "$tag" --build-arg BASE="$base" "$root/scripts/linux/packaging"
epoch=$(git -C "$root" log -1 --format=%ct 2>/dev/null || date +%s)
mkdir -p "$root/dist"

# The build volume's own subfolders only: this scratch folder, TDLib and the call engine (build-calls.sh; empty without it).
$engine run --rm $platform -v alkugram-linux-build:/build "$tag" mkdir -p "/build/$scratch" /build/calls-engine
keys=
run() {
  $engine run --rm $platform $keys \
    -v "$root":/app \
    --mount "type=volume,src=alkugram-linux-build,dst=/build/$scratch,volume-subpath=$scratch" \
    --mount "type=volume,src=alkugram-linux-build,dst=/build/tdlib,volume-subpath=tdlib,readonly" \
    --mount "type=volume,src=alkugram-linux-build,dst=/build/calls-engine,volume-subpath=calls-engine,readonly" \
    -e ALKUGRAM_SCRATCH="/build/$scratch" -e SOURCE_DATE_EPOCH="$epoch" -e ALKUGRAM_JOBS="${ALKUGRAM_JOBS:-}" \
    "$tag" sh -c "export PKG_CONFIG_PATH=/build/tdlib/\$(uname -m)/lib/pkgconfig:\$PKG_CONFIG_PATH LD_LIBRARY_PATH=/build/tdlib/\$(uname -m)/lib; $*"
}

[ $# -gt 0 ] || set -- build pack test
for step; do
  case $step in
    # Our own modules anew: after files were added the release build now and then links without their objects.
    build) run 'rm -rf "$ALKUGRAM_SCRATCH/out/Intermediates.noindex/AlkuGram.build"; scripts/linux/build.sh -c release --product alkugram && scripts/linux/build.sh -c release --product alkugram-plugin-host' ;;
    pack)
      if [ -n "${ALKUGRAM_WITH_KEYS:-}" ]; then
        private=$(mktemp -d); trap 'rm -f "$private/alkugram.keys"; rmdir "$private"' EXIT
        "$root/scripts/linux/packaging/keys.py" write "$private/alkugram.keys"
        keys="-v $private/alkugram.keys:/run/alkugram.keys:ro"
      fi
      run scripts/linux/packaging/make.sh
      keys=
      # Telegram's widget sandbox names no licence, so it is not given out (docs/widgets.md).
      if find "$root/dist/AlkuGram.AppDir" -path '*WidgetBundles*' | grep -q . || LC_ALL=C grep -rlaq "circular prototype chain" "$root/dist/AlkuGram.AppDir"; then echo "package.sh: the widget sandbox is in the package" >&2; exit 1; fi
      [ -z "${ALKUGRAM_WITH_KEYS:-}" ] || "$root/scripts/linux/packaging/keys.py" check "$root/dist/AlkuGram.AppDir" ;;
    test) ALKUGRAM_PLATFORM=${ALKUGRAM_PLATFORM:-} "$root/scripts/linux/packaging/test.sh" ;;
    *) echo "usage: $0 [build] [pack] [test]" >&2; exit 2 ;;
  esac
done
