#!/bin/bash
# Looks for dead buttons over the demo's screens (Sources/alkugram/ButtonSweep.swift, docs/buttons.md). Run through run.sh:
#   scripts/linux/sweep.sh dry|live [screens, a pattern their names begin with] [more alkugram options]
# WIDTH, HEIGHT (1112x860), SCALE (1), JOBS (4), AFTER (4 seconds), OUT (/app/.build-shots/sweep-<mode>.txt).
set -u
mode=${1:-dry} only=${2:-.}; shift; shift 2>/dev/null || true
here=$(cd "$(dirname "$0")" && pwd) app=${ALKUGRAM_SCRATCH:-/build/debug}/debug/alkugram out=${OUT:-/app/.build-shots/sweep-$mode.txt}
work=$(mktemp -d)
mkdir -p /tmp/sweep "$(dirname "$out")"
python3 -c "
from PIL import Image
Image.linear_gradient('L').resize((1200, 800)).convert('RGB').save('/tmp/sweep/a.png')
Image.radial_gradient('L').resize((900, 1200)).convert('RGB').save('/tmp/sweep/b.png')"
[ -e /tmp/.X11-unix/X9 ] || (Xvfb :9 -screen 0 1600x1200x24 >/dev/null 2>&1 &)
sleep 0.5
one() {
    name=$1 log=$work/$1.log from=0; shift
    : > "$log"
    for _ in $(seq 1 80); do
        # Screens that share one file of pressed elements each press only what is new.
        (cd /tmp && DISPLAY=:9 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 timeout 400 "$app" --demo --shot /dev/null --theme monochromeDark --in-window-menus \
            --width "${WIDTH:-1112}" --height "${HEIGHT:-860}" --scale "${SCALE:-1}" --after "${AFTER:-4}" --sweep "$mode" --sweep-from $from --sweep-seen "$work/seen" "$@") > "$work/$name.part" 2>&1
        code=$?
        cat "$work/$name.part" >> "$log"
        next=$(grep -aoE "^sweep: next [0-9]+" "$work/$name.part" | tail -1 | grep -oE "[0-9]+$")
        if [ $code = 75 ] && [ -n "$next" ]; then from=$next; continue; fi
        # (Below: what only printed, as links and files do in demo, was not mute.)
        # It died while something was pressed: that is a finding, and the sweep goes on after it.
        last=$(grep -aoE "^sweep: press [0-9]+" "$work/$name.part" | tail -1 | grep -oE "[0-9]+$")
        if [ $code != 0 ]; then
            echo "sweep: died ($code) $(grep -aE "^sweep: press" "$work/$name.part" | tail -1)" >> "$log"; grep -aE "Fatal|error" "$work/$name.part" | tail -3 >> "$log"
            [ "$mode" = live ] && [ -n "$last" ] && { from=$((last + 1)); continue; }
        fi
        break
    done
    { echo "== $name"; if [ "$mode" = live ]; then awk '/^sweep: press /{said=0} /^alkugram: /{said=1} /^sweep: mute/&&said{next} /^sweep: (mute|died|only)|not available|Fatal|pressed live/' "$log"; else grep -aE "^sweep:|Fatal" "$log" | sort | uniq; fi; } > "$work/$name.out"
    [ -n "${KEEP:-}" ] && mkdir -p "$KEEP" && cp "$log" "$KEEP/$name.log"
}
list() { grep -vE '^(#|$)' "$here/sweep-screens.txt" | grep -E "^($only)"; }
while IFS= read -r line; do
    # An option with nothing after it but two spaces has an empty value.
    name=${line%% *}; mapfile -t options < <(cut -s -d' ' -f2- <<< "$line" | tr ' ' '\n')
    while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-4}" ]; do wait -n; done
    one "$name" ${options[@]+"${options[@]}"} "$@" &
done < <(list)
wait
list | cut -d' ' -f1 | while read -r name; do cat "$work/$name.out"; done > "$out"
grep -cE "^sweep: (no|no menu|covered|edge|unheard|only|mute|died)" "$out" | sed "s|$| findings in $out|"
