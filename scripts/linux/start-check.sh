#!/bin/sh
# Starts the demo as a user's own run starts, with settings saved before (no --theme, which skips that step of main.swift),
# once for each kind of saved setting, and says which starts crashed. Run through run.sh:
#   scripts/linux/start-check.sh [program]
set -u
program=${1:-${ALKUGRAM_SCRATCH:-/build/debug}/debug/alkugram}
work=$(mktemp -d)
export DISPLAY=:19 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 HOME="$work"
Xvfb :19 -screen 0 1200x900x24 >/dev/null 2>&1 & x=$!
trap 'kill $x; rm -rf "$work"' EXIT
sleep 1
start() { # name, settings.json
  mkdir -p "$work/$1"; printf '%s' "$2" > "$work/$1/settings.json"
  case $1 in skin*) mkdir -p "$work/$1/skins/check/components"; printf '%s' '{"formatVersion":2,"id":"check","name":"Check"}' > "$work/$1/skins/check/manifest.json"
    printf '%s' '{"tokens":{"cardCornerRadius":4,"listRowHeight":36},"window":{"buttons":"left"}}' > "$work/$1/skins/check/style.json"
    [ "$1" != skinbroken ] || printf '%s' 'component Card(trailing = 1) { NoSuchView() }' > "$work/$1/skins/check/components/Card.loom" ;; esac
  if (cd /tmp && timeout 40 "$program" --demo --dir "$work/$1" --shot "$work/$1.png" --after 2) > "$work/$1.log" 2>&1 && [ -s "$work/$1.png" ]; then touch "$work/$1.ok"
  else echo "$1: did not start"; tail -2 "$work/$1.log" | cut -c1-200; fi
}
cases=0 pids=
run() { start "$@" & pids="$pids $!"; cases=$((cases + 1)); if [ $((cases % 4)) -eq 0 ]; then wait $pids; pids=; fi; }
run none '{}'
for theme in day dayClassic nightAccent dark monochrome monochromeDark; do run "$theme" "{\"theme\":\"$theme\"}"; done
run autonight '{"theme":"monochromeDark","theme.dark":"monochromeDark","theme.light":"monochrome","autonight.mode":"system","autonight.theme":"monochromeDark"}'
run accent '{"theme":"day","theme.accent.day":["#ff5500"]}'
run plain '{"theme":"nightAccent","appearance.bubbles":false,"appearance.fontSize":17}'
run russian '{"theme":"dark","language":"ru"}'
run english '{"language":"en"}'
run skin '{"theme":"day","appearance.skin":"check"}'
run skinbroken '{"theme":"dark","appearance.skin":"check"}'
run skinmissing '{"appearance.skin":"gone"}'
[ -z "$pids" ] || wait $pids
ok=$(ls "$work"/*.ok 2>/dev/null | wc -l)
echo "starts with saved settings: $ok of $cases"
[ "$ok" -eq "$cases" ]
