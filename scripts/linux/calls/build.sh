#!/bin/sh
# Inside the container of scripts/linux/build-calls.sh: the codecs, then WebRTC, tgcalls and the C API.
set -eu
arch=$(uname -m)
jobs=${JOBS:-3}
src=/build/calls-engine/src
work=/build/calls-engine/work/$arch
deps=/build/calls-engine/deps/$arch
prefix=/build/calls-engine/$arch
mkdir -p "$work" "$deps/lib" "$deps/include" "$prefix/lib"
done_() { [ -f "$deps/.$1" ] && [ "$(cat "$deps/.$1")" = "$(cat "$src/$1/.commit")" ]; }
mark() { cp "$src/$1/.commit" "$deps/.$1"; }
quiet() { log=$work/$1.log; shift; "$@" > "$log" 2>&1 || { tail -40 "$log"; exit 1; }; }

if ! done_ opus; then
  echo "== opus"
  rm -rf "$work/opus" && mkdir -p "$work/opus" && tar xzf "$src"/opus/opus-*.tar.gz -C "$work/opus" --strip-components 1
  cd "$work/opus"
  # As the iOS app builds it: DRED on, its neural weights only from a file (USE_WEIGHTS_FILE), so off without one.
  quiet opus-configure ./configure --disable-shared --enable-static --with-pic --disable-extra-programs --disable-doc \
    --disable-asm --enable-intrinsics --enable-dred --prefix="$deps" --libdir="$deps/lib" CFLAGS="-O2 -DUSE_WEIGHTS_FILE -fPIC"
  quiet opus-make make -j"$jobs" install
  mark opus
fi
if ! done_ libvpx; then
  echo "== libvpx"
  rm -rf "$work/libvpx" && mkdir -p "$work/libvpx" && cd "$work/libvpx"
  case $arch in aarch64) target=arm64-linux-gcc ;; *) target=x86_64-linux-gcc ;; esac
  LD="$CC" quiet vpx-configure bash "$src/libvpx/configure" --target=$target --prefix="$deps" --enable-pic --disable-docs \
    --disable-examples --disable-tools --disable-postproc --disable-webm-io --disable-vp9-highbitdepth \
    --disable-vp9-postproc --disable-vp9-temporal-denoising --disable-unit-tests --enable-realtime-only \
    --enable-multi-res-encoding --size-limit=8192x8192
  quiet vpx-make make -j"$jobs" install
  mark libvpx
fi
if ! done_ dav1d; then
  echo "== dav1d"
  rm -rf "$work/dav1d"
  quiet dav1d-setup meson setup "$work/dav1d" "$src/dav1d" --buildtype=release --default-library=static \
    -Db_staticpic=true -Denable_tools=false -Denable_tests=false --prefix="$deps" --libdir=lib
  quiet dav1d-make ninja -C "$work/dav1d" -j"$jobs" install
  mark dav1d
fi
if ! done_ boringssl; then
  echo "== boringssl"
  cmake -S "$src/boringssl" -B "$work/boringssl" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON > "$work/boringssl.log" 2>&1
  quiet boringssl-make ninja -C "$work/boringssl" -j"$jobs" crypto ssl
  cp "$(find "$work/boringssl" -name libcrypto.a | head -1)" "$(find "$work/boringssl" -name libssl.a | head -1)" "$deps/lib/"
  rm -rf "$deps/include/openssl" && cp -r "$src/boringssl/src/include/openssl" "$deps/include/openssl"
  mark boringssl
fi
echo "== WebRTC, tgcalls, libalkucalls"
cmake -S /app/scripts/linux/calls -B "$work/engine" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$prefix" -DCALLS_SRC="$src" -DCALLS_DEPS="$deps" > "$work/engine-configure.log" 2>&1 \
  || { tail -40 "$work/engine-configure.log"; exit 1; }
ninja -C "$work/engine" -j"$jobs" -k "${KEEP_GOING:-1}" "$@" 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\] (Building|Linking)' | head -"${LINES_MAX:-120}"
[ -f "$work/engine/libalkucalls.so" ] || { echo "the engine did not build"; exit 1; }
[ -n "$*" ] && exit 0
llvm-strip-18 --strip-unneeded -o "$prefix/lib/libalkucalls.so.new" "$work/engine/libalkucalls.so"
mv "$prefix/lib/libalkucalls.so.new" "$prefix/lib/libalkucalls.so"
grep -v '^#' /app/scripts/linux/calls/sources.commit > "$prefix/COMMITS"
ls -la "$prefix/lib"
