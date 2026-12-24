#!/bin/sh
# Builds the call engine for Linux: libalkucalls.so (tgcalls on tg_owt's WebRTC, behind the C API of
# Sources/CAlkuCalls/include/alkucalls.h) into /build/calls-engine/<arch> of the Docker volume alkugram-linux-build.
# Run on the host. The sources come from the Mac client's checkout (read only), at the commits of
# scripts/linux/calls/sources.commit, through `git archive`. JOBS (default 3) caps the compile jobs: a WebRTC file can
# take a gigabyte. The app loads the library at run time and builds and runs without it.
# ALKUGRAM_CALLS_SCRATCH=group-engine builds aside, into /build/group-engine/{work,prefix} of the volume (made on the
# first run from the shared ones), and leaves the shared library alone; run the app with
# ALKUGRAM_CALLS_LIBRARY=/build/group-engine/prefix/lib/libalkucalls.so to use it.
# ALKUGRAM_PLATFORM=linux/amd64 builds for another architecture (emulated).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
mac=${ALKUGRAM_MAC:-$HOME/AlkuGram-macOS}/submodules
engine=${ALKUGRAM_CONTAINER:-docker}
image=alkugram-calls:$(cksum < "$root/scripts/linux/calls/Dockerfile" | cut -d" " -f1)
platform=
if [ -n "${ALKUGRAM_PLATFORM:-}" ]; then
  platform="--platform $ALKUGRAM_PLATFORM"
  image=$image-$(echo "$ALKUGRAM_PLATFORM" | tr / -)
fi
$engine image inspect "$image" >/dev/null 2>&1 || $engine build $platform -t "$image" "$root/scripts/linux/calls"
run="$engine run --pull never --rm -i $platform -v alkugram-linux-build:/build -v $root:/app:ro"
scratch=${ALKUGRAM_CALLS_SCRATCH:-}
own=""
if [ -n "$scratch" ]; then
  $run "$image" sh -c "a=/build/calls-engine; m=\$(uname -m); s=/build/$scratch; mkdir -p \$s/prefix/lib \$a/work/\$m \$a/\$m
    [ -d \$s/work ] || cp -a \$a/work/\$m \$s/work" </dev/null
  machine=$($run "$image" uname -m </dev/null)
  # The same paths inside, so what is compiled already stays so.
  own="--mount type=volume,src=alkugram-linux-build,dst=/build/calls-engine/work/$machine,volume-subpath=$scratch/work"
  own="$own --mount type=volume,src=alkugram-linux-build,dst=/build/calls-engine/$machine,volume-subpath=$scratch/prefix"
fi
grep -v '^#' "$root/scripts/linux/calls/sources.commit" | while read -r name path repo commit; do
  [ -n "$name" ] || continue
  have=$($run "$image" sh -c "cat /build/calls-engine/src/$name/.commit 2>/dev/null" </dev/null || true)
  if [ "$have" = "$commit" ]; then continue; fi
  if ! git -C "$mac/$repo" cat-file -e "$commit^{commit}" 2>/dev/null; then
    echo "missing source: $name ($mac/$repo at $commit)" >&2; exit 1
  fi
  echo "copying $name at $commit"
  if [ "$path" = . ]; then tree=$commit; else tree=$commit:$path; fi
  git -C "$mac/$repo" archive --format=tar "$tree" | $run "$image" sh -c \
    "rm -rf /build/calls-engine/src/$name && mkdir -p /build/calls-engine/src/$name && tar x -C /build/calls-engine/src/$name && echo $commit > /build/calls-engine/src/$name/.commit"
done
exec $run $own -e JOBS="${JOBS:-3}" -e KEEP_GOING="${KEEP_GOING:-1}" -e LINES_MAX="${LINES_MAX:-120}" "$image" sh /app/scripts/linux/calls/build.sh "$@"
