#!/bin/sh
# Copies what Python plugins run on from AlkuGram for macOS, unchanged: pocketpy (MIT) with its bridge, and the Python side of
# the plugin API. Sources/CAlkuPocketPy/SOURCES says which Mac commit they are of.
#   scripts/sync-mac-plugins.sh [path to AlkuGram-macOS]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
mac=${1:-$HOME/AlkuGram-macOS}
from=$mac/packages/AlkuGram/Sources
target=$root/Sources/CAlkuPocketPy
mkdir -p "$target/include"
cp "$from/AlkuGramPocketPy/pocketpy.c" "$from/AlkuGramPocketPy/alkupy.c" "$from/AlkuGramPocketPy/LICENSE" "$target/"
cp "$from/AlkuGramPocketPy/include/pocketpy.h" "$from/AlkuGramPocketPy/include/alkupy.h" "$target/include/"
cp "$from/AlkuGram/AlkuGramPythonSources.swift" "$root/Sources/alkugram-plugin-host/AlkuGramPythonSources.swift"
{
  echo "AlkuGram for macOS, commit $(git -C "$mac" rev-parse HEAD)"
  echo "packages/AlkuGram/Sources/AlkuGramPocketPy: pocketpy.c, alkupy.c, LICENSE, include/"
  echo "packages/AlkuGram/Sources/AlkuGram/AlkuGramPythonSources.swift: Sources/alkugram-plugin-host/"
} > "$target/SOURCES"
