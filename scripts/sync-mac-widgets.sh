#!/bin/sh
# Copies the widget sandbox from AlkuGram for macOS, unchanged: its C++ core without Qt or ICU, the QuickJS it runs a bot's
# script in (MIT) and the three bundles. Sources/CWidgetSandbox/SOURCES says which commits they are of.
#   scripts/sync-mac-widgets.sh [path to AlkuGram-macOS]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
mac=${1:-$HOME/AlkuGram-macOS}
from=$mac/third-party/widget-sandbox
target=$root/Sources/CWidgetSandbox
js=$from/packages/ios/Sources/CQuickJS
rm -rf "$target/core" "$target/quickjs" "$target/shim" "$root/Sources/AlkuLoom/WidgetBundles"
mkdir -p "$target/core/twidget" "$target/quickjs" "$target/shim" "$root/Sources/AlkuLoom/WidgetBundles"
cp "$from"/packages/desktop/sandbox/include/twidget/*.h "$target/core/twidget/"
cp "$from"/packages/desktop/sandbox/src/*.cpp "$target/core/"
rm "$target/core/icu_intl.cpp" "$target/core/twidget/icu_intl.h" # Windows only
for name in quickjs dtoa libregexp libunicode; do cp "$js/quickjs/$name.c" "$js/quickjs/$name.h" "$target/quickjs/"; done
for name in cutils list quickjs-atom quickjs-opcode quickjs-c-atomics libregexp-opcode libunicode-table builtin-array-fromasync builtin-iterator-zip builtin-iterator-zip-keyed; do
  cp "$js/quickjs/$name.h" "$target/quickjs/"
done
cp "$js/quickjs/LICENSE" "$target/quickjs/"
cp "$from/THIRD_PARTY_NOTICES.md" "$target/"
cp "$js/shim/qjs_shim.c" "$js/include/qjs_shim.h" "$target/shim/"
for name in sandbox-bundle.js validator-bundle.js renderer-bundle.js sandbox-bundle.qbc validator-bundle.qbc; do
  cp "$from/packages/desktop/WidgetJS/$name" "$root/Sources/AlkuLoom/WidgetBundles/"
done
{
  echo "AlkuGram for macOS, commit $(git -C "$mac" rev-parse HEAD)"
  echo "third-party/widget-sandbox, commit $(git -C "$from" rev-parse HEAD)"
  echo "packages/desktop/sandbox: core/ (without icu_intl), release $(sed -n 's/.*"version": "\(.*\)".*/\1/p' "$from/VERSION.json"); Telegram's, the repository names no licence for it"
  echo "packages/ios/Sources/CQuickJS: quickjs/ (TelegramMessenger/quickjs, a fork of quickjs-ng 0.17, MIT: quickjs/LICENSE), shim/ (Telegram's)"
  echo "packages/desktop/WidgetJS: Sources/AlkuLoom/WidgetBundles/ (linkedom ISC, parse5 MIT and css-tree MIT are inside: THIRD_PARTY_NOTICES.md)"
  echo "alkuwidget.cpp, include/alkuwidget.h: this repository"
} > "$target/SOURCES"
