#!/usr/bin/env bash
# How the region_poison and region_stores campaigns compare and report, with stub compilers and made-up programs. A fault
# has the case, each run's exit status, match or MISMATCH, and lengths; a planted text must be in nothing the campaign
# prints or leaves, also when it is stopped. A difference, a program or compiler that is stopped, reaches its time limit or
# prints too much, missing output, an over-refusal and a compiler status that is neither a build nor a refusal are each a
# fault. First, with programs that only report their limits: both core limits are one byte, and nothing starts when they
# cannot be. Every program has an environment of its own.   tools/fuzz/test-region-output.sh FUZZER   (tools/fuzz/main.ab, built)
set -euo pipefail
fuzzer=$(realpath -- "${1:?usage: tools/fuzz/test-region-output.sh FUZZER}")
work=$(mktemp -d "${TMPDIR:-/tmp}/region-output-test.XXXXXXXX")
running=''
cleanup() {
    [[ -z $running ]] || kill -KILL "$running" 2>/dev/null || true
    rm -rf -- "$work"
}
trap cleanup EXIT
marker=PLANTED-VALUE
axis=''
fail() { echo "region output test: $*" >&2; exit 1; }

# The compiler: the program it makes prints each of its cases as $STUB/<number> says (a right line when there is no such
# file). An inline reference is always right. `refuse` is a diagnostic in the case's lines.
cat > "$work/stub" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
source=$2 out=$4
baseline=0
[[ ${0##*/} != baseline ]] || baseline=1
reference=0
[[ $source != */reference* ]] || reference=1
echo "note: PLANTED-VALUE" >&2
echo "PLANTED-VALUE"
if ((reference)) && [[ -e $STUB/reference ]]; then exit "$(cat "$STUB/reference")"; fi
how() { if ((reference)); then echo ok; elif ((baseline)); then cat "$STUB/baseline$1" 2>/dev/null || echo ok; else cat "$STUB/$1" 2>/dev/null || echo ok; fi; }
refused=0
merged=''
[[ $source != */together0/* || ! -e $STUB/merged ]] || merged=$(cat "$STUB/merged")
if [[ -n $merged && $merged != 0 ]]; then
    grep -n '^fun case[0-9]*(' "$source" | while IFS=: read -r line text; do
        printf 'error[E_SEMANTIC]: region.planted\n  --> %s:%s:1\n' "$source" "$line" >&2
    done
    case $merged in
        kill) kill -KILL $$ ;;
        hang) sleep 60 ;;
        *) exit "$merged" ;;
    esac
fi
while IFS=: read -r line text; do
    number=${text#fun case}
    number=${number%%(*}
    if [[ $merged == 0 ]]; then printf 'error[E_SEMANTIC]: region.planted\n  --> %s:%s:1\n' "$source" "$line" >&2; fi
    case $(how "$number") in
        refuse) printf 'error[E_SEMANTIC]: region.planted\n  --> %s:%s:1\n' "$source" "$line" >&2; refused=1 ;;
        compiler-crash) kill -KILL $$ ;;
        limits) awk '/^Max core/ { print $5, $6 }' /proc/self/limits > "$STUB/compiler-limits" ;;
        started) : > "$STUB/compiler-started" ;;
        compiler-odd) exit 3 ;;
        compiler-hang) sleep 60 ;;
        compiler-loud) head -c 3000000 /dev/zero | tr '\0' x >&2; exit 1 ;;
    esac
done < <(grep -n '^fun case[0-9]*(' "$source")
((refused == 0)) || exit 1
{
    echo '#!/usr/bin/env bash'
    grep -o '^fun case[0-9]*(' "$source" | tr -dc '0-9\n' | while read -r number; do
        echo "echo PLANTED-VALUE >&2"
        case $(how "$number") in
            ok|refuse) echo "echo c$number=right-$number" ;;
            different) echo "echo c$number=PLANTED-VALUE" ;;
            poison) echo "if [[ \${ABLA_MEMORY_RESET_POISON:-} == 1 ]]; then echo c$number=PLANTED-VALUE; else echo c$number=right-$number; fi" ;;
            crash) echo "echo PLANTED-VALUE; kill -KILL \$\$" ;;
            hang) echo "echo PLANTED-VALUE; sleep 60" ;;
            missing) ;;
            loud) echo "echo c$number=right-$number; head -c 3000000 /dev/zero | tr '\\0' x" ;;
            limits) echo "echo c$number=right-$number; awk '/^Max core/ { print \$5, \$6 }' /proc/self/limits > \"\$STUB/limits\"" ;;
            started) echo "echo c$number=right-$number; : > \"\$STUB/started\"" ;;
        esac
    done
} > "$out"
chmod +x "$out"
STUB
chmod +x "$work/stub"
cp "$work/stub" "$work/compiler"
cp "$work/stub" "$work/baseline"

# region_stores: every escape is refused in its lines unless $STUB/escape<number> is `ok` (then it builds, and its program
# says it ran); the controls print the marker, and end as $STUB/<mode> says. Their right output is not known here, so what
# they print is always a mismatch: that a right one passes takes a real compiler.
cat > "$work/stores" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
source=$2 out=$4
echo "note: PLANTED-VALUE" >&2
echo "PLANTED-VALUE"
place=$(dirname "$source")
mode=${out##*/}
if [[ $source == */build-wasm.ab ]]; then
    for mode in w w-dev; do echo PLANTED-VALUE > "$place/$mode.wasm"; done
    printf '#!/bin/sh\n' > "$out"
    exit 0
fi
if [[ $place == */controls ]]; then
    case $(cat "$STUB/$mode" 2>/dev/null || echo wrong) in
        wrong) body='echo PLANTED-VALUE' ;;
        crash) body='echo PLANTED-VALUE; kill -KILL $$' ;;
        hang) body='echo PLANTED-VALUE; sleep 60' ;;
        loud) body="head -c 3000000 /dev/zero | tr '\\0' x" ;;
        compiler-odd) exit 3 ;;
        refuse) line=$(grep -n '^fun case2(' "$source"); printf 'error[E_SEMANTIC]: region.planted\n  --> %s:%s:1\n' "$source" "${line%%:*}" >&2; exit 1 ;;
    esac
    printf '#!/usr/bin/env bash\necho PLANTED-VALUE >&2\n%s\n' "$body" > "$out"
    chmod +x "$out"
    exit 0
fi
refused=0
merged=''
[[ $place != */escapes || ! -e $STUB/merged ]] || merged=$(cat "$STUB/merged")
if [[ -n $merged ]]; then
    grep -n '^fun case[0-9]*(' "$source" | while IFS=: read -r line text; do
        printf 'error[E_SEMANTIC]: region.planted\n  --> %s:%s:1\n' "$source" "$line" >&2
    done
    case $merged in
        kill) kill -KILL $$ ;;
        hang) sleep 60 ;;
        0) printf '#!/bin/sh\n' > "$out" ;;
    esac
    exit "$merged"
fi
only=${place##*/escape}
while IFS=: read -r line text; do
    number=${text#fun case}
    number=${number%%(*}
    [[ $place == */escapes ]] || number=$only
    how=$(cat "$STUB/escape$number" 2>/dev/null || echo refuse)
    [[ $how != odd || $place == */escapes ]] || exit 3
    if [[ $how == refuse ]]; then printf 'error[E_SEMANTIC]: region.planted\n  --> %s:%s:1\n' "$source" "$line" >&2; refused=1; fi
    if [[ $how == elsewhere ]]; then printf 'error[E_SEMANTIC]: region.planted\n  --> %s:1:1\n' "$source" >&2; refused=1; fi
done < <(grep -n '^fun case[0-9]*(' "$source")
((refused == 0)) || exit 1
printf '#!/usr/bin/env bash\n: > "%s/ran"\necho PLANTED-VALUE\n' "$STUB" > "$out"
chmod +x "$out"
STUB
chmod +x "$work/stores"

# The fuzzer, for the case NAME, with only the variables it needs: a program's environment has nothing else.
fuzz() {
    local name=$1
    shift
    mkdir -p "$work/stub-$name" "$work/root-$name/build"
    local campaign=(--compiler "$work/compiler" --region-poison)
    [[ $name != stores-* ]] || campaign=(--compiler "$work/stores" --region-stores)
    exec env -i PATH="$PATH" STUB="$work/stub-$name" ABLA_FUZZ_ROOT="$work/root-$name" ${axis:+"$axis"} "$fuzzer" \
        "${campaign[@]}" --seeds 1 --checks 8 "$@"
}

# run NAME EXPECTED-EXIT [NUMBER=HOW...] [-- fuzzer options]: 8 cases of seed 1, the output in $work/NAME.out.
run() {
    local name=$1 expected=$2 status=0
    shift 2
    mkdir -p "$work/stub-$name"
    while (($#)) && [[ $1 == *=* ]]; do printf '%s\n' "${1#*=}" > "$work/stub-$name/${1%%=*}"; shift; done
    (($# == 0)) || shift
    (fuzz "$name" --timeout 3 "$@") > "$work/$name.out" 2>&1 || status=$?
    [[ $status == "$expected" ]] || { grep -v "$marker" "$work/$name.out" >&2; fail "$name: exit $status, not $expected"; }
    clean "$name"
}
clean() {
    local file
    [[ -f $work/$1.out && -d $work/root-$1 ]] || fail "$1: there is no output to check"
    if grep -q "$marker" "$work/$1.out"; then fail "$1: the campaign printed a planted value"; fi
    if grep -q 'x\{100\}' "$work/$1.out"; then fail "$1: the campaign printed a program's long output"; fi
    # (a made-up program is a script that has the marker: only what the campaign leaves besides it counts. One file at a
    # time: the status of a find that runs grep on several says nothing about which matched.)
    local list=$work/files-$1
    find "$work/root-$1" -type f ! -name fast ! -name release ! -name wasm-driver ! -name 'w*.wasm' > "$list"
    while IFS= read -r file; do
        if grep -q "$marker" "$file"; then fail "$1: a file has a planted value: ${file##*/}"; fi
        [[ ${file##*/} == program.ab || ${file##*/} == build-wasm.ab ]] || fail "$1: the campaign left another file: ${file##*/}"
    done < "$list"
}
says() { grep -F -- "$2" "$work/$1.out" >/dev/null || { grep -v "$marker" "$work/$1.out" >&2; fail "$1: nothing says: $2"; }; }

if [[ -e /proc/self/limits ]]; then
    # A soft limit of 0 outside is raised to one byte, and both limits are one byte in the compiler and in a program.
    (ulimit -S -c 0; run limits 0 0=limits)
    for who in compiler-limits limits; do
        [[ $(cat "$work/stub-limits/$who" 2>/dev/null) == '1 1' ]] ||
            fail "limits: $who is '$(cat "$work/stub-limits/$who" 2>/dev/null)', not '1 1': nothing else was run"
    done
    # A hard limit of 0 cannot be raised: neither the compiler nor a program starts, and no case passes.
    (ulimit -c 0; run zero 1 0=started 1=started 2=started 3=started 4=started 5=started 6=started 7=started)
    [[ ! -e $work/stub-zero/started && ! -e $work/stub-zero/compiler-started ]] || fail 'zero: something started'
else
    echo 'region output: the core limits are not checked here'
fi

# Every run, each with files of its own: those that wait for a time limit all at once, the rest four at a time beside
# them. What each said is checked after.
waiting=''
pids=''
count=0
finished() {
    local pid
    for pid in $pids; do wait "$pid" || exit 1; done
    pids=''
}
start() {
    run "$@" &
    pids="$pids $!"
    count=$((count + 1))
    ((count % 4 != 0)) || finished
}
for run in 'hang 1 7=hang' 'compiler-hang 1 6=compiler-hang' 'stores-crash 1 fast=crash release=hang' \
    'merged-hang 1 merged=hang 3=different' 'stores-merged-hang 1 merged=hang escape3=ok'; do
    # shellcheck disable=SC2086
    run $run &
    waiting="$waiting $!"
done
start match 0
start kept 0 -- --keep
start different 1 3=different
start poison 1 2=poison
start crash 1 0=crash
start missing 1 5=missing
start loud 1 4=loud
start refused 0 1=refuse
start over 1 1=refuse -- --baseline "$work/baseline"
start escape 0 1=refuse baseline1=different -- --baseline "$work/baseline"
start compiler-odd 1 6=compiler-odd
start compiler-crash 1 6=compiler-crash
start compiler-loud 1 6=compiler-loud
start stores-wrong 1
start stores-accepted 1 escape3=ok
start stores-elsewhere 1 escape5=elsewhere
start stores-odd 1 escape4=odd
start stores-loud 1 fast=loud release=compiler-odd
start stores-refused 1 fast=refuse
axis=ABLA_FUZZ_PRUNE=1 start stores-axis 1
start reference-odd 1 reference=2
start baseline-odd 1 1=refuse baseline1=compiler-odd -- --baseline "$work/baseline"
for end in 0 2 kill; do
    start "merged-$end" 1 merged=$end 3=different
    start "stores-merged-$end" 1 merged=$end escape3=ok
done
finished
pids=$waiting
finished

says match 'region poison seed 1: 8 cases: 8 built and printed their reference, 0 refused'
says different '(1 faults;'
says different 'case 3: fast status 0 MISMATCH length 16, fast with reset poison status 0 MISMATCH length 16'
says poison 'case 2: fast status 0 match length 10, fast with reset poison status 0 MISMATCH length 16'
says crash 'case 0: fast status 137 MISMATCH length 0'
says hang 'case 7: fast status 124 MISMATCH length 0'
says missing 'case 5: fast status 0 MISMATCH length 0'
says loud 'case 4: fast status 141 MISMATCH length 0'
says refused '7 built and printed their reference, 1 refused (no baseline)'
says over 'over-refusal: case 1: baseline fast status 0 match length 10'
says escape 'the baseline prints something else in 1, refuses 0'
says compiler-odd "case 6: the compiler's status is 3"
says compiler-crash "case 6: the compiler's status is 137"
says compiler-hang "case 6: the compiler's status is 124"
says compiler-loud "case 6: the compiler's status is 141"

says stores-wrong '(4 faults)'
says stores-wrong 'fast: controls status 0 MISMATCH length 14; release: controls status 0 MISMATCH length 14; wasm: controls status'
! grep -q 'escape case' "$work/stores-wrong.out" || fail 'stores-wrong: a refused escape is a fault'
says stores-accepted '(5 faults): escape case 3'
says stores-accepted ': accepted'
[[ ! -e $work/stub-stores-accepted/ran ]] || fail 'stores-accepted: the accepted program ran'
says stores-elsewhere 'escape case 5: refused by no diagnostic in its lines'
says stores-odd "escape case 4: the compiler's status is 3"
says stores-crash 'fast: controls status 137 MISMATCH length 0; release: controls status 124 MISMATCH length 0'
says stores-loud 'fast: controls status 141 MISMATCH length 0; release: the controls do not build (compiler status 3, refused cases: none found)'
says stores-refused 'fast: the controls do not build (compiler status 1, refused cases: 2)'
says stores-axis 'ABLA_FUZZ_PRUNE is not supported here'

# A merged build with a diagnostic on every case's lines that is not a refusal: no case counts as refused, so the one that
# differs (or the escape that builds) is found alone. With status 0 that is all; any other status is a fault of its own.
for end in 0 2 kill hang; do
    case $end in kill) status=137 ;; hang) status=124 ;; *) status=$end ;; esac
    says "merged-$end" '8 built and printed their reference, 0 refused'
    says "merged-$end" 'case 3: fast status 0 MISMATCH length 16'
    says "stores-merged-$end" 'escape case 3'
    says "stores-merged-$end" ': accepted'
    [[ ! -e $work/stub-stores-merged-$end/ran ]] || fail "stores-merged-$end: the accepted program ran"
    if [[ $end == 0 ]]; then
        if grep -q "the compiler's status is" "$work/merged-0.out" "$work/stores-merged-0.out"; then fail 'merged-0: status 0 is a fault'; fi
    else
        says "merged-$end" "cases together: the compiler's status is $status"
        says "stores-merged-$end" "escapes together: the compiler's status is $status"
    fi
done
# The same for the other builds: the reference, what is left of the cases, a case alone and the baseline.
says reference-odd "reference together: the compiler's status is 2"
says reference-odd 'its inline reference gave no line (not built, compiler status 2)'
says baseline-odd "baseline case 1: the compiler's status is 3"

# Killed while a program that has printed the marker runs: nothing is left but the programs.
mkdir -p "$work/stub-killed"
echo hang > "$work/stub-killed/0"
fuzz killed --timeout 20 > "$work/killed.out" 2>&1 &
running=$!
for ((tick = 0; tick < 100; tick++)); do
    [[ ! -x $work/root-killed/build/fuzz-abla/region-poison-1/together0/fast ]] || break
    sleep 0.1
done
[[ -x $work/root-killed/build/fuzz-abla/region-poison-1/together0/fast ]] || fail 'killed: no program was made'
sleep 1
kill -KILL "$running"
wait "$running" 2>/dev/null || true
running=''
clean killed

echo 'region output: each difference, stopped or odd program and compiler, missing or long output and over-refusal is a fault, with only its fixed fields'
