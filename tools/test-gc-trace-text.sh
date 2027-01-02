#!/usr/bin/env bash
# ABLA_GC_TRACE=1 writes plain text: printable characters, tabs and newlines. Its lines are written as (text, length)
# pairs, and a length one past its message wrote the string's terminating NUL into the trace (" after, " 9, and the
# phases and adaptive lines), which made grep treat the trace as binary. tests/cases/gc-trace-text makes the collector
# print each kind of line (live, phases, the adaptive sweep; a --fast build's foreground collector prints the live
# lines), in release and --fast builds; and every trace call in host.ab and background.ab passes the lengths of its literal pieces.
set -euo pipefail
# Its release program must be a release build: a --fast one has no background collector, so no phases, adaptive or lazy lines.
unset ABLA_TEST_FAST_BUILDS
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out="$root/build/gc-trace-text"
rm -rf "$out"
mkdir -p "$out"
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/gc-trace-text/main.ab -o "$out/trace-$mode" "${flags[@]}" > "$out/build-$mode.log" 2>&1 \
        || { cat "$out/build-$mode.log" >&2; echo "gc trace text: ($mode) did not build" >&2; exit 1; }
    status=0
    ABLA_GC_TRACE=1 "$out/trace-$mode" > "$out/run-$mode.out" 2> "$out/trace-$mode.txt" || status=$?
    [[ $status -eq 0 && $(cat "$out/run-$mode.out") == "gc trace text ok: 1350126000000 319999600000" ]] ||
        { echo "gc trace text ($mode): status $status: $(cat "$out/run-$mode.out")" >&2; exit 1; }
    # A --fast build has no background collector by default (tools/test-gc-default.sh), so no phases or adaptive lines.
    lines=('gc: live ')
    [[ $mode == release ]] && lines+=('gc: phases us, pages ' 'gc: adaptive, parallel ' 'gc: lazy sweep, slots ')
    for line in "${lines[@]}"; do
        LC_ALL=C grep -a -- "^$line" "$out/trace-$mode.txt" > /dev/null ||
            { echo "gc trace text ($mode): the trace has no \"$line\" line" >&2; exit 1; }
    done
    # Every collection, by either collector, says how it found its pointers, so tools/windows/measure-crt-switch.ps1 can
    # count the lazy lookups: one reason line per live line (the background collector once printed none).
    lives=$(LC_ALL=C grep -a -c -- "^gc: live " "$out/trace-$mode.txt" || true)
    reasons=$(LC_ALL=C grep -a -c -- "^gc: directory reason [0-9]*$" "$out/trace-$mode.txt" || true)
    [[ $reasons -eq $lives ]] ||
        { echo "gc trace text ($mode): $reasons directory reason lines for $lives collections" >&2; exit 1; }
    other=$(LC_ALL=C tr -d '\t\n -~' < "$out/trace-$mode.txt" | wc -c)
    [[ $other -eq 0 ]] ||
        { echo "gc trace text ($mode): $other bytes that are not printable text in the trace" >&2; exit 1; }
    echo "gc trace text ($mode): $(wc -l < "$out/trace-$mode.txt") lines of plain text"
done

# Every trace call, also the ones the program above never reaches (freezes, stops, the parallel mark): the lengths it passes
# for its literal pieces must be theirs (\n counts one). One too long writes the NUL; one too short cuts the text.
hosts=("$root"/stdlib/abla/runtime/platform/{host,background}.ab)
calls=$(cat "${hosts[@]}" | grep -c '__ablaRuntimeHostStwTrace("' || true)
[[ $calls -gt 10 ]] || { echo "gc trace text: only $calls trace calls found in ${hosts[*]}" >&2; exit 1; }
bad=$(cat "${hosts[@]}" | grep -n -o '__ablaRuntimeHostStwTrace("[^"]*", [0-9]*,[^"]*"[^"]*", [0-9]*)' | awk '
    function bytes(text) { gsub(/\\n|\\t|\\\\|\\"/, "x", text); return length(text) }
    {
        line = $0
        sub(/:.*/, "", line)
        rest = $0
        sub(/^[0-9]+:__ablaRuntimeHostStwTrace\("/, "", rest)
        message = rest; sub(/", [0-9]+,.*/, "", message)
        first = rest; sub(/^[^"]*", /, "", first); sub(/,.*/, "", first)
        match(rest, /"[^"]*", [0-9]+\)$/)
        tail = substr(rest, RSTART + 1)
        second = tail; sub(/^.*", /, "", second); sub(/\)$/, "", second)
        sub(/", [0-9]+\)$/, "", tail)
        if (bytes(message) != first + 0 || bytes(tail) != second + 0)
            printf "line %s: \"%s\" %s (is %d), \"%s\" %s (is %d)\n", line, message, first, bytes(message), tail, second, bytes(tail)
    }')
[[ -z $bad ]] || { echo "gc trace text: these lengths do not match their text:" >&2; echo "$bad" >&2; exit 1; }
echo "gc trace text: the $calls trace calls in host.ab and background.ab pass their pieces' lengths"
