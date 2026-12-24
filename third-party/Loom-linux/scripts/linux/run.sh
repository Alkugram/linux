#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
image=loom-linux:6.4-$(cksum < "$root/scripts/linux/Dockerfile" | cut -d" " -f1)
engine=${LOOM_CONTAINER:-docker}
if ! $engine image inspect "$image" >/dev/null 2>&1; then
  $engine build -t "$image" "$root/scripts/linux"
fi
tty=
[ -t 0 ] && [ -t 1 ] && tty=-it
exec $engine run --rm $tty \
  -v "$root":/loom \
  -v "$root/../LoomLinux":/LoomLinux \
  -v loom-linux-build:/build \
  ${LOOM_RUN_ARGS:-} \
  "$image" sh -c "$*"
