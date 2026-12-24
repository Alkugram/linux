#!/bin/sh
# Builds the package in the container and prints only errors and the result; its exit code is swift build's. Run through run.sh.
# ALKUGRAM_JOBS caps the parallel compile jobs, for a computer short of memory.
set -u
log=$(mktemp)
trap 'rm -f "$log"' EXIT
code=0
swift build --scratch-path "${ALKUGRAM_SCRATCH:-/build/debug}" -Xswiftc -diagnostic-style=llvm ${ALKUGRAM_JOBS:+--jobs "$ALKUGRAM_JOBS"} "$@" > "$log" 2>&1 || code=$?
shown=$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E "error:|Build complete|Compiling AlkuGram|Build failed" | grep -v "SwiftCompile normal" | head -60)
[ -z "$shown" ] || printf '%s\n' "$shown"
# A linker's or a crashed compiler's words are not "error:" lines.
if [ $code -ne 0 ]; then
  echo "build.sh: swift build ended with $code; its last lines:" >&2
  sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -vE '^\[[0-9]+[/ ]' | tail -25 | cut -c1-400 >&2
fi
exit $code
