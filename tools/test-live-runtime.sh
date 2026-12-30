#!/usr/bin/env bash
# The suite may run a dynamic compiler or a static artifact without its package.
# Exercise the split with the profiled artifact and its verified host template.
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export ABLA_SYSROOT=$work ABLA_STDLIB=$PWD/stdlib ABLA_CACHE_DIR=$work/cache
export ABLA_LIVE_TRACE=1 ABLA_JIT_CACHE_TRACE=1
ln -s "$PWD/stdlib" "$work/stdlib"
ln -s "$PWD/runtime" "$work/runtime"
mkdir "$work/orc-runtime-v1"
host=$work/orc-runtime-v1/host.ab
hello=tests/cases/tour/01-hello.ab
require_split() {
    if ! grep -Fxq "live: verified split runtime" "$1" || grep -q "unsplit fallback" "$1"; then
        cat "$1" >&2
        exit 1
    fi
}
run_hello() {
    "$compiler" run --fast --offline "$hello" >"$work/out" 2>"$work/err" || { cat "$work/err"; exit 1; }
    [[ $(cat "$work/out") == 'Hello, Abla!' ]]
}
if [[ $# -lt 2 || ${2:-} == --dynamic ]]; then
    echo invalid >"$host"
    run_hello
    if grep -q "verified split runtime" "$work/err"; then cat "$work/err"; exit 1; fi
    if [[ ${2:-} == --dynamic ]] && grep -q "unsplit fallback" "$work/err"; then cat "$work/err"; exit 1; fi
    echo 'live runtime: unsplit launch without a usable template'
    exit 0
fi
template=$2
# For a generated entry built with the digest hook assignment omitted. A
# valid template and embedded object alone must never authorize the split.
if [[ ${3:-} == --unregistered ]]; then
    cp "$template" "$host"
    run_hello
    grep -q "unsplit fallback" "$work/err"
    if grep -q "verified split runtime" "$work/err"; then cat "$work/err"; exit 1; fi
    echo "live runtime: unregistered host digest refused"
    exit 0
fi
if tools/compiler-profile/build.sh "$compiler" "$work/invalid" "$work/missing" >"$work/log" 2>&1; then
    echo 'static entry accepted a missing ORC payload' >&2
    exit 1
fi
grep -q 'missing or damaged ORC payload' "$work/log"
cp "$template" "$host"
for trace in stored hit; do
    run_hello
    require_split "$work/err"
    grep -q "\[jit-cache\] $trace " "$work/err"
done
printf '!' | dd of="$host" bs=1 seek=8192 conv=notrunc status=none
run_hello
grep -q 'unsplit fallback' "$work/err"
rm "$host"
run_hello
grep -q 'unsplit fallback' "$work/err"
cp "$template" "$host"
cp tests/cases/live-runtime/identity.ab.in "$work/identity.ab"
"$compiler" run --fast --offline "$work/identity.ab" -- "$host" >"$work/result" 2>"$work/log"
require_split "$work/log"
grep -q 'E_LIVE_RUNTIME:' "$work/result"
cmp "$host" "$template"
# The existing fixture includes a failed initializer, recovery, globals under
# collection and a lambda introduced and dropped by a later generation.
for trace in stored hit; do
    cp tests/cases/live-jit/reload.ab "$work/reload.ab"
    status=0
    "$compiler" run --fast --offline "$work/reload.ab" -- "$work/reload.ab" >"$work/result" 2>"$work/log" || status=$?
    if [[ $status != 42 ]] || grep -q ': FAIL' "$work/result"; then
        tail -n 10 "$work/result" "$work/log"; exit 1
    fi
    require_split "$work/log"
    grep -q "\[jit-cache\] $trace " "$work/log"
    grep -q 'the next reload applies: ok' "$work/result"
done
edits=4
if [[ ${3:-} == --long ]]; then edits=50; fi
sed "s/i < 50/i < $edits/;s/result == 67/result == $((edits+17))/" tests/cases/live-runtime/worker.ab.in >"$work/worker.ab"
"$compiler" run --fast --offline "$work/worker.ab" -- "$work/worker.ab" >"$work/result" 2>"$work/log" ||
    { tail -n 10 "$work/result" "$work/log"; exit 1; }
require_split "$work/log"
grep -q "worker $((edits+17)) drops 1" "$work/result"
echo "live runtime: startup, fallback, restart, rollback and $edits edits with a worker passed"
