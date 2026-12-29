#!/usr/bin/env bash
# linuxTcpReceiveDescriptor (abla/sys/linux/net): the count/EOF/errno status, the capacity bounds and the descriptor left
# open (tests/cases/receive-descriptor). webSocketServerReceive and the postgres client read through it.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/receive-descriptor-test"
mkdir -p "$out"
cd "$root"
"$compiler" build tests/cases/receive-descriptor/main.ab -o "$out/program" --fast --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
status=0
timeout 20 "$root/tools/run-limited.sh" "$out/program" > "$out/run.log" 2>&1 || status=$?
[[ $status -ne 124 ]] || { cat "$out/run.log" >&2; echo "receive descriptor: FAIL, a read hung for 20 s (a refused capacity must return, not wait)" >&2; exit 1; }
{ [[ $status -eq 0 ]] && grep -q 'receive-descriptor: ok' "$out/run.log"; } || { cat "$out/run.log" >&2; echo "receive descriptor: status $status" >&2; exit 1; }
# Around the 17408-byte stack area, for linuxTcpReceiveDescriptor and httpAsyncPlainRead: on the main thread, and in a worker thread whose
# stack is 64 KiB (a thread's stack follows the soft limit), which an area of 64 KiB overflowed. The environment is emptied before the
# limit drops: it lies on the main thread's stack, and one as large as nix-shell's leaves too little of 64 KiB.
"$compiler" build tests/cases/receive-descriptor/sizes.ab -o "$out/sizes" --fast --no-cache > "$out/build-sizes.log" 2>&1 || { cat "$out/build-sizes.log" >&2; exit 1; }
for stack in main 64; do
    status=0
    if [[ $stack == main ]]; then timeout 40 "$out/sizes" > "$out/sizes-$stack.log" 2>&1 || status=$?
    else timeout 40 env -i "$BASH" -c 'ulimit -S -s "$1"; exec "$0" thread' "$out/sizes" "$stack" > "$out/sizes-$stack.log" 2>&1 || status=$?; fi
    { [[ $status -eq 0 ]] && grep -q 'receive-sizes: ok' "$out/sizes-$stack.log"; } || { cat "$out/sizes-$stack.log" >&2; echo "receive descriptor: sizes ($stack) status $status (124: a read waited)" >&2; exit 1; }
done
# Dropped texts are collected: 20000 reads are 320 MB and more, and the program's peak (VmHWM, read while it runs) stays under 100 MB.
# (Not for linuxTcpReceiveDescriptor's reads below 17408 bytes: a loop of those alone reaches no collection.)
# Linux only: the peak comes from /proc.
for reads in 'async 16384' 'async 20000' 'descriptor 20000'; do
    [[ -r /proc/self/status ]] || break
    kind=${reads% *} size=${reads#* }
    [[ -x "$out/growth-$kind" && "$out/growth-$kind" -nt "$out/build.log" ]] ||
        "$compiler" build "tests/cases/receive-descriptor/growth-$kind.ab" -o "$out/growth-$kind" --fast --no-cache > "$out/build-growth.log" 2>&1 ||
        { cat "$out/build-growth.log" >&2; exit 1; }
    timeout 40 "$out/growth-$kind" "$size" 20000 > "$out/growth.log" 2>&1 &
    pid=$! peak=0
    while line=$(grep VmHWM "/proc/$(pgrep -P $pid || echo $pid)/status" 2> /dev/null); do peak=$(awk '{print $2}' <<< "$line"); done
    status=0
    wait $pid || status=$?
    [[ $status -eq 0 && $(cat "$out/growth.log") == "read $((size * 20000))" && $peak -gt 0 && $peak -lt 102400 ]] ||
        { cat "$out/growth.log" >&2; echo "receive descriptor: growth ($reads) status $status, peak $peak KB" >&2; exit 1; }
done
echo 'receive descriptor: a descriptor read reports bytes, EOF or errno, refuses capacities outside 1..1048576 and keeps the descriptor open'
