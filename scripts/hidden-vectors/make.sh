#!/bin/sh
# On a Mac: compiles AlkuGram for macOS' own AlkuGramHiddenCrypto.swift and writes what it seals to Tests/AlkuLoomTests/Fixtures/hidden-mac.json;
# with a file (what the Linux tests wrote with ALKUGRAM_HIDDEN_OUT) it opens that instead. The keys are invented.
set -eu
here=$(cd "$(dirname "$0")" && pwd); work=$(mktemp -d)
cp "${ALKUGRAM_MAC:-$HOME/AlkuGram-macOS}/packages/AlkuGram/Sources/AlkuGram/AlkuGramHiddenCrypto.swift" "$here/main.swift" "$work/"
swiftc -O "$work"/*.swift -o "$work/vectors"
if [ $# -gt 0 ]; then "$work/vectors" "$1"; else "$work/vectors" > "$here/../../Tests/AlkuLoomTests/Fixtures/hidden-mac.json"; fi
