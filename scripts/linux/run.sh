#!/bin/sh
# Runs a command in the Linux build container: this repo at /app (Loom is in third-party),
# build products in the Docker volume alkugram-linux-build at /build.
# ALKUGRAM_PLATFORM=linux/amd64 uses an image of that architecture (emulated on another one; TDLib is kept per
# architecture, but give Swift a scratch folder of its own with ALKUGRAM_SCRATCH).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
image=alkugram-linux:$(cksum < "$root/scripts/linux/Dockerfile" | cut -d" " -f1)
platform=
if [ -n "${ALKUGRAM_PLATFORM:-}" ]; then
  platform="--platform $ALKUGRAM_PLATFORM"
  image=$image-$(echo "$ALKUGRAM_PLATFORM" | tr / -)
fi
engine=${ALKUGRAM_CONTAINER:-docker}
if ! $engine image inspect "$image" >/dev/null 2>&1; then
  $engine build $platform -t "$image" "$root/scripts/linux"
fi
tty=
# The user's own API credentials, if they put them there; mounted read-only, never copied.
config=
[ -d "$HOME/.config/AlkuGram" ] && config="-v $HOME/.config/AlkuGram:/root/.config/AlkuGram:ro"
[ -t 0 ] && [ -t 1 ] && tty=-it
exec $engine run --rm $tty $platform \
  -v "$root":/app \
  -v alkugram-linux-build:/build \
  -e ALKUGRAM_SCRATCH="${ALKUGRAM_SCRATCH:-/build/debug}" \
  $config \
  ${ALKUGRAM_RUN_ARGS:-} \
  "$image" sh -c "export PKG_CONFIG_PATH=/build/tdlib/\$(uname -m)/lib/pkgconfig:\$PKG_CONFIG_PATH LD_LIBRARY_PATH=/build/tdlib/\$(uname -m)/lib; $*"
