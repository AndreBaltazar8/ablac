#!/usr/bin/env bash
# The compiler counts the processors it may use itself, with no `nproc` or `getconf` (Windows has neither, and the compiler then used one core):
# tests/cases/processor-count prints the count and the two limits taken from it. A `taskset` limit counts; on Windows the process's affinity
# does, here under Wine (skipped with a message without it or lld-link).
# Usage: tools/test-processor-count.sh [<compiler>]
set -euo pipefail
export LC_ALL=C
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
[[ $(uname -s) == Linux ]] || { echo "processor-count: Linux only"; exit 0; }
unset ABLA_NATIVE_JOBS ABLA_WASM_OPT_CORES
out=build/processor-count
rm -rf "$out"
mkdir -p "$out/tools"
fail() { echo "processor-count: $1" >&2; exit 1; }
# A tool that is run after all is seen: it gives a count no answer below has.
for tool in nproc getconf; do
    printf '#!/bin/sh\necho 7777\n' > "$out/tools/$tool"
    chmod +x "$out/tools/$tool"
done
export PATH="$PWD/$out/tools:$PATH"
least() { if (($1 < $2)); then echo "$1"; else echo "$2"; fi; }
# The CPUs this script may use, one by one.
cpus=()
IFS=, read -ra ranges <<< "$(awk '/^Cpus_allowed_list:/ { print $2 }' /proc/self/status)"
for range in "${ranges[@]}"; do for ((cpu = ${range%-*}; cpu <= ${range#*-}; cpu++)); do cpus+=("$cpu"); done; done
expected() { echo "$1 $(least "$1" 32) $(least "$1" 4)"; }

"$compiler" build tests/cases/processor-count/main.ab -o "$out/linux" --fast --no-cache > "$out/linux.log" 2>&1 || { cat "$out/linux.log" >&2; fail "the case did not build"; }
got=$("$out/linux")
[[ $got == "$(expected ${#cpus[@]})" ]] || fail "Linux: '$got' with ${#cpus[@]} CPUs"
got=$(taskset -c "${cpus[0]}" "$out/linux")
[[ $got == "1 1 1" ]] || fail "Linux: '$got' with one CPU"
# A number set for a limit is taken as it is, up to the most there can be; anything else is 1.
for case in "3:3 3" "0:1 1" "x:1 1" "5x:5 5" "50:32 50" "99999999999999999999:32 64"; do
    got=$(ABLA_NATIVE_JOBS=${case%%:*} ABLA_WASM_OPT_CORES=${case%%:*} "$out/linux")
    [[ ${got#* } == "${case#*:}" ]] || fail "'${case%%:*}' gives '${got#* }', not '${case#*:}'"
done

command -v lld-link > /dev/null || { echo "processor-count: right on Linux; Wine skipped (no lld-link)"; exit 0; }
"$compiler" build tests/cases/processor-count/main.ab --target x86_64-windows -o "$out/windows.exe" --fast --no-cache > "$out/windows.log" 2>&1 ||
    { cat "$out/windows.log" >&2; fail "the case did not build for Windows"; }
for count in "${#cpus[@]}" 1; do
    # Windows gives a process at most the 64 CPUs of its group.
    ((count <= 64)) || continue
    allowed=$(IFS=,; echo "${cpus[*]:0:count}")
    status=0
    got=$(taskset -c "$allowed" tools/windows/wine-run.sh "$out/windows.exe" 2> "$out/windows.err") || status=$?
    [[ $status != 125 ]] || { echo "processor-count: right on Linux; Wine skipped (not installed)"; exit 0; }
    got=${got//$'\r'/}
    [[ $status == 0 && $got == "$(expected "$count")" ]] || fail "Windows ($status): '$got' with $count CPUs: $(cat "$out/windows.err")"
done
echo "processor-count: the CPUs the compiler may use, taskset's limit included, on Linux and under Wine, without nproc or getconf"
