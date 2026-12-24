#!/bin/sh
# Builds TDLib's JSON client (libtdjson) inside the container into /build/tdlib/<arch>.
# Run through run.sh: scripts/linux/run.sh scripts/linux/build-tdlib.sh
set -eu
commit=${TDLIB_COMMIT:-$(cat "$(dirname "$0")/tdlib.commit" 2>/dev/null || echo origin/master)}
arch=$(uname -m)
src=/build/td-src
prefix=/build/tdlib/$arch
if [ ! -d "$src/.git" ]; then
  git clone https://github.com/tdlib/td.git "$src"
fi
cd "$src"
git fetch -q origin
git checkout -q "$commit"
echo "TDLib at $(git describe --tags --always) ($(git rev-parse --short HEAD))"
mkdir -p "/build/td-build/$arch"
cd "/build/td-build/$arch"
rm -f CMakeCache.txt
CC=clang CXX=clang++ cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DTD_ENABLE_LTO=OFF "$src"
cmake --build . --target tdjson -j"${JOBS:-3}"
mkdir -p "$prefix/lib" "$prefix/include/td/telegram"
cp -P libtdjson.so* "$prefix/lib/"
cp "$src/td/telegram/td_json_client.h" "$prefix/include/td/telegram/"
cp td/telegram/tdjson_export.h "$prefix/include/td/telegram/"
git -C "$src" rev-parse HEAD > "$prefix/COMMIT"
ls -la "$prefix/lib"
mkdir -p "$prefix/lib/pkgconfig"
cat > "$prefix/lib/pkgconfig/tdjson.pc" <<PC
prefix=$prefix
Name: tdjson
Description: TDLib JSON client
Version: $(git -C "$src" describe --tags --always)
Cflags: -I\${prefix}/include
Libs: -L\${prefix}/lib -ltdjson
PC
