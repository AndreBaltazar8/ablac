#!/usr/bin/env bash
# What a failed build says: a compile-time evaluation failure names its file,
# line and column and is the whole diagnosis (no code-generation noise after
# it); positions count characters; a missing entry file and a program with
# no main each say so once, with the error count matching the error lines; a
# main with parameters is refused (main.parameters) with help;
# compile-time effects follow scope.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases=$project_root/tests/cases/diagnostics
output=$project_root/build/compile-time-diagnostics
rm -rf "$output"
mkdir -p "$output"

fail() {
    echo "compile-time diagnostics: $1" >&2
    cat "$2" >&2
    exit 1
}

# build <case> <log>: the build must fail; the summary's total must match
# the error lines.
build_fails() {
    if (cd "$cases" && "$compiler" build "$1" -o "$output/program") \
        >"$2" 2>&1; then
        fail "$1 built" "$2"
    fi
    local errors total
    errors=$(grep -c '^error\[' "$2" || true)
    total=$(sed -nE 's/.* ([0-9]+) total error.*/\1/p' "$2")
    [[ -z $total || $errors -eq $total ]] || fail "$1: $errors error lines, $total counted" "$2"
}

log=$output/index.log
build_fails compile-time-index.ab "$log"
[[ $(grep -c '^error\[' "$log") -eq 1 ]] || fail "index: not one error" "$log"
grep -qx 'error\[E_EVAL_OUT_OF_BOUNDS\]: index 7 out of bounds for array of size 3' "$log" ||
    fail "index: no evaluation error" "$log"
grep -q '^source\[eval\]:compile-time-index.ab:48:61$' "$log" || fail "index: no record" "$log"
grep -q '^  --> compile-time-index.ab:1:49$' "$log" || fail "index: no line:column" "$log"
! grep -qE 'E_IR_|E_LLVM_' "$log" || fail "index: code-generation noise" "$log"
grep -qx 'compile-time evaluation failed: 1 error(s)' "$log" || fail "index: summary" "$log"
grep -q '^  = note: in `#compute()` at compile-time-index.ab:7:9$' "$log" || fail "index: no note naming the site" "$log"

log=$output/unicode.log
build_fails unicode-column.ab "$log"
# The first record's line and column, counted in characters from its offset.
record=$(grep -m1 '^source\[semantic\]:unicode-column.ab:' "$log") || fail "unicode: no record" "$log"
begin=$(echo "$record" | awk -F: '{ print $(NF-1) }')
before=$(head -c "$begin" "$cases/unicode-column.ab")
line=$(( $(printf '%s' "$before" | wc -l) + 1 ))
column=$(( $(printf '%s' "$before" | tail -n1 | LC_ALL=en_US.UTF-8 wc -m) + 1 ))
[[ $(printf '%s' "$before" | tail -n1 | wc -c) -gt $column ]] ||
    fail "unicode: the case has no multibyte character before the error" "$log"
grep -q "^  --> unicode-column.ab:$line:$column\$" "$log" ||
    fail "unicode: expected unicode-column.ab:$line:$column" "$log"

log=$output/memory.log
# The evaluator has no program heap (natively, by default, the site answers as the program does). A cache
# of its own: the build cache is the same for every tier, and a default-tier build of the case succeeds.
(export ABLA_COMPILE_EVAL=interp ABLA_CACHE_DIR="$output/memory-cache"; build_fails compile-time-memory.ab "$log")
grep -q '^error\[E_EVAL_MEMORY_UNAVAILABLE\]: `runtimeMemoryLiveBytes` has no program heap' "$log" ||
    fail "memory: not denied" "$log"
! grep -q '`runtimeMemoryCollect` has no program heap' "$log" ||
    fail "memory: a collection alone is a no-op, not an error" "$log"

log=$output/compile-fun.log
build_fails compile-fun-at-run-time.ab "$log"
grep -q '^detail: compile.call-runtime:twice' "$log" ||
    fail "compile fun at run time: not reported" "$log"
! grep -qE 'E_IR_|E_LLVM_' "$log" || fail "compile fun at run time: code-generation noise" "$log"

log=$output/run-time-local.log
build_fails run-time-local-in-compile.ab "$log"
grep -q '^detail: compile.runtime-local:n' "$log" ||
    fail "run-time local in #: not reported" "$log"
! grep -qE 'E_IR_|E_LLVM_|E_EVAL_' "$log" || fail "run-time local in #: noise" "$log"

log=$output/parse-error.log
build_fails parse-error-before-main.ab "$log"
! grep -q 'E_NO_MAIN' "$log" || fail "parse error: a skipped main reported missing" "$log"

# The source declaration, before private names and overloads get internal names.
entry_failure() {
    local name=$1 text=$2 phrase=$3 line=$4 mode phase
    printf '// entry\n%s\n' "$text" >"$output/$name.ab"
    for mode in check fast build; do
        local args=(build "$name.ab" -o main)
        if [[ $mode == check ]]; then args=(check "$name.ab"); fi
        if [[ $mode == fast ]]; then args+=(--fast); fi
        local log="$output/$name-$mode.log"
        if (cd "$output" && "$compiler" "${args[@]}" --offline) >"$log" 2>&1; then
            fail "$mode: accepted $name" "$log"
        fi
        grep -Fq 'error[E_NO_MAIN]:' "$log" && grep -Fq -- "$phrase" "$log" &&
            grep -Fq "  --> $name.ab:$line:" "$log" || fail "$mode: $name" "$log"
        phase=Build
        if [[ $mode == check ]]; then phase=Check; fi
        grep -Fxq "$phase failed: 0 parser, 0 extension, 0 semantic, 1 IR, 1 total error(s)" "$log" ||
            fail "$mode: wrong summary for $name" "$log"
    done
}
entry_failure overload $'fun main {}\nfun main(x: int) {}' 'Several functions' 2
grep -Fq '  --> overload.ab:3:1' "$output/overload-check.log" || fail 'second main' "$output/overload-check.log"
entry_failure private 'private fun main {}' 'cannot be private' 2
entry_failure generic 'fun <T> main() {}' 'cannot be generic' 2
entry_failure ct 'compile fun main {}' 'compile-time function' 2
entry_failure upper 'fun Main {}' 'lowercase' 2
entry_failure example_test 'fun example {}' 'ablac test example_test.ab' 1
entry_failure library 'fun helper {}' '--emit object' 1

for mode in check build; do
    log=$output/library-legacy-$mode.log
    if (cd "$output" && "$compiler" --diagnostic-format=legacy "$mode" library.ab --offline) >"$log" 2>&1; then
        fail "$mode: accepted library in legacy mode" "$log"
    fi
    grep -Fxq 'LLVM compilation failed: 0 parser, 0 extension, 0 semantic, 1 IR, 1 total error(s)' "$log" ||
        fail "$mode: changed legacy summary" "$log"
done

log=$output/no-main.log
build_fails no-main.ab "$log"
[[ $(grep -c '^error\[' "$log") -eq 1 ]] || fail "no-main: not one error" "$log"
grep -q '^error\[E_NO_MAIN\]' "$log" || fail "no-main: no E_NO_MAIN" "$log"

# LLVM text emission can run in a checkout where its usual scratch path is unavailable.
mkdir "$output/no-scratch"
touch "$output/no-scratch/build"
log=$output/emit-llvm-no-main.log
if (cd "$output/no-scratch" && "$compiler" --emit-llvm "$cases/no-main.ab" --offline) \
    >"$output/no-main.ll" 2>"$log"; then
    fail "emit-llvm: no-main.ab built" "$log"
fi
[[ ! -s $output/no-main.ll ]] || fail "emit-llvm: wrote IR after failure" "$log"
[[ $(grep -c '^error\[' "$log") -eq 1 ]] || fail "emit-llvm: not one error" "$log"
grep -q '^error\[E_NO_MAIN\]' "$log" || fail "emit-llvm: no E_NO_MAIN" "$log"
grep -q '^help: .*--emit object' "$log" || fail "emit-llvm: no help for a library object" "$log"
grep -q '^help: .*--emit object' "$output/no-main.log" ||
    fail "no-main: no help for a library object" "$output/no-main.log"
log=$output/object-no-main.log
(cd "$cases" && "$compiler" build no-main.ab --emit object --fast -o "$output/library.o") \
    >"$log" 2>&1 || fail "object: no-main.ab did not build" "$log"
[[ -s $output/library.o ]] || fail "object: missing library.o" "$log"

# A foreign entry suffices for host IR and library artifacts. Executables
# still need main, even when the object for the same source is cached.
cat > "$output/export-only.ab" <<'AB'
@export("score_export")
fun twice(n: int): int = n * 2
AB
(
    cd "$output"
    export ABLA_CACHE_DIR="$output/export-cache"
    "$compiler" --emit-llvm export-only.ab > export-only.ll
    grep -q '@score_export' export-only.ll
    # In-process run also needs main, including the second compilation
    # when formatting an erased float pulls in the runtime bridge.
    cat > export-float.ab <<'AB'
fun show(value: any): string = "$value"
@export("score_float")
fun score(): int = show(1.5).size
AB
    for source in export-only.ab export-float.ab; do
        log="$source.run.log"
        status=0
        "$compiler" run "$source" >"$log" 2>&1 || status=$?
        [[ $status == 1 && $(grep -c '^error\[' "$log") == 1 ]] ||
            fail "$source: expected one run error and status 1" "$log"
        grep -q '^error\[E_NO_MAIN\]' "$log" || fail "$source: no E_NO_MAIN on run" "$log"
        grep -q '^help: .*--emit object' "$log" || fail "$source: no library help on run" "$log"
    done
    for kind in object static-library shared-library; do
        "$compiler" build export-only.ab --fast --emit "$kind" -o "scores-$kind"
        [[ -s scores-$kind ]]
    done
    for profile in default fast; do
        flags=()
        if [[ $profile == fast ]]; then flags+=(--fast); fi
        for mode in implicit explicit; do
            if [[ $mode == explicit ]]; then flags+=(--emit executable); fi
            log="export-$profile-$mode.log"
            status=0
            "$compiler" build export-only.ab "${flags[@]}" -o scores >"$log" 2>&1 || status=$?
            [[ $status == 1 && ! -e scores ]] || fail "export-only: unexpected result $status" "$log"
            grep -q '^error\[E_NO_MAIN\]' "$log" || fail "export-only: no E_NO_MAIN" "$log"
            grep -q '^help: .*--emit object.*--emit shared-library' "$log" || fail "export-only: no library help" "$log"
            [[ $(grep -c '^error\[' "$log") == 1 ]] && grep -q '1 IR, 1 total error' "$log" ||
                fail "export-only: wrong error count" "$log"
        done
    done
)

# A main with parameters (the entry calls it with none, so it built and trapped at start) is refused once, with the help.
log=$output/main-parameters.log
build_fails main-parameters.ab "$log"
[[ $(grep -c '^error\[' "$log") -eq 1 ]] || fail "main-parameters: not one error" "$log"
grep -q 'main.parameters' "$log" || fail "main-parameters: no main.parameters" "$log"
grep -q 'help: read the program.s arguments with processArgument' "$log" || fail "main-parameters: no help" "$log"

log=$output/missing.log
build_fails missing.ab "$log"
grep -q '^error\[E_SOURCE_NOT_FOUND\]: no such file: missing.ab$' "$log" ||
    fail "missing: not reported" "$log"
! grep -q 'E_NO_MAIN' "$log" || fail "missing: reported as no main" "$log"
if (cd "$cases" && "$compiler" run missing.ab) >"$log" 2>&1; then fail "run missing ran" "$log"; fi
grep -q 'E_SOURCE_NOT_FOUND' "$log" || fail "run missing: not reported" "$log"

# Effects follow scope: a parameter or local named like an effectful function
# isn't charged its effects, a call of the function itself is.
log=$output/scoped-effects.log
build_fails scoped-call-effects.ab "$log"
[[ $(grep -c '^detail: compile.effect-denied:' "$log") -eq 2 ]] ||
    fail "scoped effects: not two denials" "$log"
grep -q 'effect-denied:trusted.native:printsInBody->loud->poke->' "$log" ||
    fail "scoped effects: a call beside a lambda parameter not charged" "$log"
grep -q 'effect-denied:trusted.native:printsBeforeLocal->later->poke->' "$log" ||
    fail "scoped effects: a call before a local not charged" "$log"
! grep -q 'allowed\|quiet' "$log" || fail "scoped effects: a parameter charged" "$log"

# A plain semantic failure should bypass IR without changing the report.
check_lowering() {
    local expected=$1 status=0
    cat > "$output/rejected.ab"
    ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" build "$output/rejected.ab" --no-cache -o "$output/rejected" >"$log" 2>&1 || status=$?
    [[ $status == 1 && ! -e "$output/rejected" ]] || fail "expected a rejected build" "$log"
    grep -F "frontend.lowering.$expected" "$log" >/dev/null || fail "expected lowering $expected" "$log"
    grep -F '1 semantic, 0 IR, 1 total error(s)' "$log" >/dev/null || fail "wrong semantic error count" "$log"
}
check_lowering skip:semantic <<'ABLA'
fun main { if (1) return }
ABLA
check_lowering end: <<'ABLA'
compile fun twice(n: int): int = n + n
fun main { if (1) return }
ABLA

# A move error comes from lowering, even in check where LLVM never runs.
cat >"$output/moved.ab" <<'AB'
class Job(var work: int)
resource class Queue(val jobs: array<Job>)
fun main {
    val job = Job(4)
    val q = Mutex(Queue([move(job)]))
    job.work = 7
    q.with { var state -> state.jobs.size }
}
AB
for mode in check build; do
    for format in human legacy; do
        log=$output/moved-$mode-$format.log
        prefix='LLVM compilation'
        if [[ $format == human ]]; then
            if [[ $mode == check ]]; then prefix=Check; else prefix=Build; fi
        fi
        status=0
        (cd "$output" && "$compiler" "--diagnostic-format=$format" "$mode" moved.ab --offline) >"$log" 2>&1 || status=$?
        [[ $status == 1 ]] && grep -Fq 'ownership.use-after-move:job' "$log" &&
            grep -Fxq "$prefix failed: 0 parser, 0 extension, 0 semantic, 1 IR, 1 total error(s)" "$log" ||
            fail "$mode: ownership summary ($format)" "$log"
    done
done
echo "compile-time diagnostics: located, counted, no code-generation noise"
