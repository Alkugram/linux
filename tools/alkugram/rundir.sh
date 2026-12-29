#!/bin/bash
# rundir.sh BUILT_PRODUCTS FOLDER LIBRARY_FOLDER... : the built program and its files in FOLDER, laid out as in a package, for running a build made
# in a container outside it. The services start with an empty environment, so the libraries have to lie beside them.
set -euo pipefail
products=$(realpath "$1") folder=$2 root=$(realpath "$(dirname "$0")/../.."); shift 2
[ ! -e "$folder" ] || { echo "$folder exists: remove it or choose another"; exit 1; }
mkdir -p "$folder"; folder=$(realpath "$folder")
for path in "$products"/*; do
  name=$(basename "$path")
  case $name in *.o|*.swiftmodule|*.build|*.a) continue;; esac
  if [ -L "$path" ]; then target=$(readlink "$path"); ln -s "${target/#\/tg\//$root/}" "$folder/$name"
  elif [ -d "$path" ]; then ln -s "$path" "$folder/$name"
  else ln "$path" "$folder/$name" 2>/dev/null || cp "$path" "$folder/$name"; fi
done
for libraries in "$@"; do for path in "$libraries"/*.so*; do [ -e "$path" ] && ln -sfn "$(realpath "$path")" "$folder/$(basename "$path")"; done; done
echo "$folder: $(ls "$folder" | wc -l) files, $(find "$folder" -xtype l | wc -l) broken links"
