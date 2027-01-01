#!/usr/bin/env bash
# Checking one function's body must not change how another is checked (BootstrapAnalyzer.startBody, src/sema.ab). With
# ABLA_CHECK_BODY_STATE=1 the compiler compares what a body's check is inside of (loops, transactions, regions, a Mutex callback, a
# generator, `#`) before every body and after the last one with its state before the first, and stops when something stayed behind.
# The programs use each of those; the compiler's own source is the largest. ABLA_CHECK_BODY_STATE=2 is the test's own test.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* || $compiler != */* ]] || compiler=$PWD/$compiler
cd "$root"
log=$(mktemp "${TMPDIR:-/tmp}/abla-body-state.XXXXXX")
trap 'rm -f "$log"' EXIT
fail() {
    echo "body state: $*" >&2
    exit 1
}
programs=(
    tests/cases/stm/basic.ab
    tests/cases/channel/last.ab
    tests/cases/lazy/class-compile-time.ab
    tests/cases/body-state/main.ab
    src/orc_main.ab
)
for program in "${programs[@]}"; do
    if ! ABLA_CHECK_BODY_STATE=1 "$compiler" check --no-cache "$program" > "$log" 2>&1; then
        cat "$log" >&2
        fail "$program does not check under ABLA_CHECK_BODY_STATE=1"
    fi
done
if ABLA_CHECK_BODY_STATE=2 "$compiler" check --no-cache tests/cases/body-state/main.ab > "$log" 2>&1; then
    fail 'the planted state was not noticed: the check does not run'
fi
grep -qF 'left state behind (ABLA_CHECK_BODY_STATE)' "$log" || { cat "$log" >&2; fail 'the planted state ended the check in another way'; }
echo "body state: ${#programs[@]} programs leave nothing behind between bodies"
