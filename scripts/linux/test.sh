#!/bin/bash
# Runs every test, the suites side by side and the large one in parts. Run through run.sh: scripts/linux/test.sh
# Fails when a test failed, a part died, or fewer tests ran than there are. PARTS (4) is how many the large suite gets.
set -u
scratch=${ALKUGRAM_SCRATCH:-/build/debug} parts=${PARTS:-4} logs=$(mktemp -d) bad=0
swift build --build-tests --scratch-path "$scratch" ${ALKUGRAM_JOBS:+--jobs "$ALKUGRAM_JOBS"} > "$logs/build" 2>&1 || { grep -E "error:" "$logs/build" | head -20; echo "build failed"; exit 1; }
cd "$scratch"/out/Products/Debug-linux-*/ || exit 1
start() { ( "./$1-test-runner" ${3:+"$3"} > "$logs/$2.log" 2>&1; echo $? > "$logs/$2.code" ) & }
expected=0
for runner in *Tests-test-runner; do
    suite=${runner%-test-runner}
    "./$runner" --list-tests 2>/dev/null | grep -E '^[A-Za-z_]+\.[A-Za-z_0-9]+/test' > "$logs/$suite.list"
    count=$(wc -l < "$logs/$suite.list"); expected=$((expected + count))
    if [ "$count" -lt 150 ]; then start "$suite" "$suite"; continue; fi
    cut -d/ -f1 "$logs/$suite.list" | uniq -c | sort -rn | awk -v n="$parts" '{ p = (NR - 1) % (2 * n); if (p >= n) p = 2 * n - 1 - p; a[p] = a[p] (a[p] ? "," : "") $2 } END { for (p in a) print a[p] }' > "$logs/$suite.parts"
    i=0; while read -r classes; do i=$((i + 1)); start "$suite" "$suite-$i" "$classes"; done < "$logs/$suite.parts"
done
wait
ran=0 skipped=0
for code in "$logs"/*.code; do
    log=${code%.code}.log name=$(basename "${code%.code}")
    line=$(grep -E "Executed [0-9]+ tests?" "$log" | tail -1)
    n=$(echo "$line" | grep -oE "Executed [0-9]+" | grep -oE "[0-9]+"); s=$(echo "$line" | grep -oE "[0-9]+ tests? skipped" | grep -oE "^[0-9]+")
    ran=$((ran + ${n:-0})) skipped=$((skipped + ${s:-0}))
    [ "$(cat "$code")" = 0 ] || { bad=1; echo "$name: exit $(cat "$code")"; grep -E "error:|Fatal|crashed" "$log" | cut -c1-300 | head -20; }
done
echo "$ran of $expected tests ran, $skipped skipped, $([ $bad = 0 ] && echo "no failures" || echo FAILED)"
[ $bad = 0 ] && [ "$ran" = "$expected" ]
