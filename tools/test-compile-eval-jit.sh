#!/usr/bin/env bash
# Compile-time sites run as native code under ABLA_COMPILE_EVAL=jit and give the
# interpreter's results; a site the native tier cannot take yet is interpreted.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/compile-eval-jit"
output_directory="$project_root/build/compile-eval-jit"
mkdir -p "$output_directory"

run_case() { # mode name expected-status
    local mode=$1 name=$2 expected=$3
    ABLA_COMPILE_EVAL=$mode ABLA_COMPILE_EVAL_TRACE=1 "$compiler" build \
        "$cases/$name.ab" -o "$output_directory/$name-$mode" --no-cache \
        2> "$output_directory/$name-$mode.trace"
    set +e
    "$output_directory/$name-$mode"
    local status=$?
    set -e
    if [[ $status -ne $expected ]]; then
        echo "compile-eval-jit: $name under $mode exited $status, expected $expected" >&2
        cat "$output_directory/$name-$mode.trace" >&2
        exit 1
    fi
}

for mode in interp jit; do
    run_case "$mode" scalars 42
    run_case "$mode" fallback 33
    run_case "$mode" globals 42
    run_case "$mode" globals-stale 42
    run_case "$mode" globals-exchange 42
    run_case "$mode" codec 42
    run_case "$mode" reach 42
    run_case "$mode" delegates 42
done

# A bare compiler payload run from the repository root has no ABLA_SYSROOT, so the standard
# library's modules are "stdlib/..." with a relative root: the library must still be recognized,
# else a compile-time global initializer ran twice (#810: globals.ab exited 1, silently).
payload=$compiler
[[ -x $compiler.bin ]] && payload=$compiler.bin
if [[ $("$payload" --version 2>/dev/null) == ablac* ]]; then
    (
        cd "$project_root"
        unset ABLA_SYSROOT
        ABLA_COMPILE_EVAL=jit "$payload" build "$cases/globals.ab" \
            -o "$output_directory/globals-bare" --no-cache 2> "$output_directory/globals-bare.trace"
    )
    bare_status=0
    "$output_directory/globals-bare" || bare_status=$?
    [[ $bare_status -eq 42 ]] || {
        echo "compile-eval-jit: globals under jit without ABLA_SYSROOT exited $bare_status, expected 42" >&2
        exit 1
    }
fi

# A delegated compile global is kept as its delegate on both tiers: the native sites
# (six, one of them the seed global's initializer) see each other's changes, and the interpreted one's change, which no setter
# can pass in, leaves the last site interpreted.
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/delegates-jit.trace" || true)
[[ $native -eq 6 ]] || { echo "compile-eval-jit: $native native sites in delegates.ab, expected 6" >&2; cat "$output_directory/delegates-jit.trace" >&2; exit 1; }
grep -q 'interpreted at .*: compile global .*counted changed in an interpreted evaluation' \
    "$output_directory/delegates-jit.trace"

# Native compile-time code retains local roots across explicit collections, and
# allocation pressure collects by default (the interpreter has no heap to measure).
run_case jit memory 42
# The ordinary-global root oracle has no compile-time sites; exercise it at runtime.
run_case jit memory-global-runtime 42
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/memory-jit.trace" || true)
[[ $native -eq 2 ]] || { echo "compile-eval-jit: $native native sites in memory.ab, expected 2" >&2; cat "$output_directory/memory-jit.trace" >&2; exit 1; }

# Every scalar site (six expressions and one action) ran natively.
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/scalars-jit.trace" || true)
if [[ $native -ne 7 ]]; then
    echo "compile-eval-jit: $native native sites in scalars.ab, expected 7" >&2
    cat "$output_directory/scalars-jit.trace" >&2
    exit 1
fi
if grep -q 'interpreted at' "$output_directory/scalars-jit.trace"; then
    echo "compile-eval-jit: a scalar site fell back to the interpreter" >&2
    cat "$output_directory/scalars-jit.trace" >&2
    exit 1
fi
# The trace reports each generation's size and cost by phase (preparation includes the write analysis, which has a
# note of its own; analysis is the slice's alone).
grep -q '^note\[ct-jit\]: generation [0-9]*: [0-9]* declarations, [0-9]* functions; preparation [0-9]* ms (with the write analysis), analysis [0-9]* ms, lowering [0-9]* ms, emission [0-9]* ms, code [0-9]* ms$' \
    "$output_directory/scalars-jit.trace"
# The interpreter tier never prepares a slice.
if grep -q 'ct-jit' "$output_directory/scalars-interp.trace"; then
    echo "compile-eval-jit: the interpreter tier used the native tier" >&2
    exit 1
fi
# Arrays and objects come back natively and a compiler API call runs through the
# bridge (five native sites); a site reading a global whose initializer is
# compile-time code is interpreted, with the reason.
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/fallback-jit.trace" || true)
[[ $native -eq 5 ]] || { echo "compile-eval-jit: $native native sites in fallback.ab, expected 5" >&2; cat "$output_directory/fallback-jit.trace" >&2; exit 1; }
grep -q 'interpreted at .*: reaches extern:"compiler" fun compilerApplyTransform, which takes a function' \
    "$output_directory/fallback-jit.trace"

grep -q 'native at' "$output_directory/codec-jit.trace"
if grep -q 'interpreted at' "$output_directory/codec-jit.trace"; then
    echo "compile-eval-jit: the codec site fell back to the interpreter" >&2
    cat "$output_directory/codec-jit.trace" >&2
    exit 1
fi

# Compile globals: the interpreted site changes the counter, which goes back into the
# generation through its setter, so every other site (five, one a compiler API call
# through the bridge) stays native.
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/globals-jit.trace" || true)
[[ $native -eq 5 ]] || { echo "compile-eval-jit: $native native sites in globals.ab, expected 5" >&2; cat "$output_directory/globals-jit.trace" >&2; exit 1; }
grep -q 'compile global .*counter changed in an interpreted evaluation: passed in' \
    "$output_directory/globals-jit.trace"
# A changed global without a setter leaves the rest of the pass interpreted.
grep -q 'interpreted at .*: compile global .*grid changed in an interpreted evaluation' \
    "$output_directory/globals-stale-jit.trace"
# Strings, f64 and arrays of them go back in: the three native sites stay native.
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/globals-exchange-jit.trace" || true)
[[ $native -eq 3 ]] || { echo "compile-eval-jit: $native native sites in globals-exchange.ab, expected 3" >&2; cat "$output_directory/globals-exchange-jit.trace" >&2; exit 1; }
for global in trail scale counts names; do
    grep -q "compile global .*$global changed in an interpreted evaluation: passed in" \
        "$output_directory/globals-exchange-jit.trace"
done

# A native compile-time code that stops is a diagnostic; the compiler survives it (an
# error status, not a signal or a panic's 101). Each case: name, mode, environment.
stop_case() { # name mode [VAR=value...]
    local name=$1 mode=$2 status
    shift 2
    set +e
    env "$@" ABLA_COMPILE_EVAL=$mode ABLA_COMPILE_EVAL_TRACE=1 "$compiler" build \
        "$cases/$name.ab" -o "$output_directory/$name-$mode" --no-cache \
        2> "$output_directory/$name-$mode.trace"
    status=$?
    set -e
    if [[ $status -eq 0 || $status -ge 101 ]]; then
        echo "compile-eval-jit: $name.ab under $mode compiled with status $status" >&2
        cat "$output_directory/$name-$mode.trace" >&2
        exit 1
    fi
}

# A runtime panic is the interpreter's error, same code and text, at the site; the
# sites after it are interpreted.
for name in stop stop-divide stop-remainder stop-panic stop-exit; do
    stop_case "$name" jit
    stop_case "$name" interp
    jit_error=$(grep -m1 '^error\[' "$output_directory/$name-jit.trace")
    interp_error=$(grep -m1 '^error\[' "$output_directory/$name-interp.trace")
    if [[ $jit_error != "$interp_error" ]]; then
        echo "compile-eval-jit: $name.ab: native \"$jit_error\", interpreter \"$interp_error\"" >&2
        exit 1
    fi
done
grep -q '^error\[E_EVAL_OUT_OF_BOUNDS\]: index 5 out of bounds for array of size 2$' \
    "$output_directory/stop-jit.trace"
grep -q 'interpreted at .*: an earlier compile-time evaluation of this pass stopped' \
    "$output_directory/stop-jit.trace"
grep -q '^error\[E_EVAL_DIVISION_BY_ZERO\]: division by zero$' \
    "$output_directory/stop-divide-jit.trace"
grep -Fqx 'error[E_EVAL_DIVISION_BY_ZERO]: remainder by zero' "$output_directory/stop-remainder-jit.trace"
# `panic` and `exit` stop the evaluation, with no capability granted.
grep -q '^error\[E_CT_PANIC\]: the table is empty$' "$output_directory/stop-panic-jit.trace"
grep -q 'native at .*stop-panic.ab' "$output_directory/stop-panic-jit.trace"
grep -q '^error\[E_CT_STOPPED\]: compile-time code called exit(3)$' \
    "$output_directory/stop-exit-jit.trace"
grep -q 'native at .*stop-exit.ab' "$output_directory/stop-exit-jit.trace"
# So do they with trusted.native granted, where compile-time code makes real
# system calls: each is one error, in either tier.
mkdir -p "$output_directory/stop-native"
for mode in jit interp; do
    stop_case stop-native/main "$mode"
    grep -q '^error\[E_CT_PANIC\]: from compile time$' "$output_directory/stop-native/main-$mode.trace"
    grep -q '^error\[E_CT_STOPPED\]: compile-time code called exit(3)$' \
        "$output_directory/stop-native/main-$mode.trace"
done

# An endless native evaluation stops at the time limit, placed at its site (native code has no line table).
stop_case endless jit ABLA_COMPILE_EVAL_TIME_LIMIT=1
grep -q '^error\[E_CT_TIME_LIMIT\]: compile-time evaluation ran past the time limit (1 s' \
    "$output_directory/endless-jit.trace"
grep -q "^  --> .*endless.ab:[0-9]*:[0-9]* (its \`#\` site: the native tier's code has no line table)" \
    "$output_directory/endless-jit.trace"

# Recursion past the end of the stack in native code is the evaluator's stack error.
stop_case deep jit
grep -q "^error\[E_EVAL_STACK_DEPTH\]: compile-time evaluation used up the compiler's stack" \
    "$output_directory/deep-jit.trace"

# Two compilations in one process: a program whose compile-time code builds another.
# The inner compilation runs inside the outer pass, so it is interpreted and the outer
# pass keeps its generation; each starts with fresh compile globals.
(
    cd "$project_root"
    ABLA_COMPILE_EVAL=jit ABLA_COMPILE_EVAL_TRACE=1 "$compiler" build \
        "$cases/twice/outer.ab" -o "$output_directory/outer-jit" --no-cache \
        2> "$output_directory/twice-jit.trace"
)
set +e
"$output_directory/outer-jit"
outer=$?
"$output_directory/inner"
inner=$?
set -e
if [[ $outer -ne 42 || $inner -ne 42 ]]; then
    echo "compile-eval-jit: twice: outer $outer, inner $inner, expected 42 and 42" >&2
    cat "$output_directory/twice-jit.trace" >&2
    exit 1
fi
grep -q '^note\[ct-jit\]: native at .*outer.ab' "$output_directory/twice-jit.trace"

# The site naming compilerApplyTransform is interpreted; the other five (`base`'s own,
# one reading `base`, whose initializer is compile-time code, the global function call,
# the moved scalar, the f32 template) stay native.
native=$(grep -c '^note\[ct-jit\]: native at' "$output_directory/reach-jit.trace" || true)
interpreted=$(grep -c 'interpreted at' "$output_directory/reach-jit.trace" || true)
if [[ $native -ne 5 || $interpreted -ne 1 ]] ||
    ! grep -q 'interpreted at .*: reaches extern:"compiler" fun compilerApplyTransform' \
        "$output_directory/reach-jit.trace"; then
    echo "compile-eval-jit: reach.ab: $native native, $interpreted interpreted, expected 5 and 1" >&2
    cat "$output_directory/reach-jit.trace" >&2
    exit 1
fi

# A granted program (abla/json registers subparsers) stays native.
mkdir -p "$output_directory/granted"
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode ABLA_COMPILE_EVAL_TRACE=1 "$compiler" build \
        "$cases/granted/main.ab" -o "$output_directory/granted/$mode" --no-cache \
        2> "$output_directory/granted/$mode.trace"
    set +e
    "$output_directory/granted/$mode"
    granted=$?
    set -e
    if [[ $granted -ne 42 ]]; then
        echo "compile-eval-jit: granted under $mode exited $granted, expected 42" >&2
        cat "$output_directory/granted/$mode.trace" >&2
        exit 1
    fi
done
if ! grep -q '^note\[ct-jit\]: native at' "$output_directory/granted/jit.trace" ||
    grep -q 'interpreted at' "$output_directory/granted/jit.trace"; then
    echo "compile-eval-jit: the granted program fell back to the interpreter" >&2
    cat "$output_directory/granted/jit.trace" >&2
    exit 1
fi

echo "compile-eval-jit: native compile-time sites agree with the interpreter, granted programs included"
