#!/usr/bin/env bash
# Arrays of numbers and bools are stored densely and box on demand.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/arrays-dense"
mkdir -p "$output_directory"

# A float array read must reach the join as a double on both storage paths.
"$compiler" --emit-llvm "$project_root/tests/cases/modules/scalar-array-setters.ab" > "$output_directory/words.ll"
grep -Fq "call double @abla_array_get_f64(" "$output_directory/words.ll" || { echo "missing f64 array read" >&2; exit 1; }

# Exercise the release bridge even when the suite defaults to fast builds.
(
    unset ABLA_TEST_FAST_BUILDS
    ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$project_root/tests/cases/arrays-dense/literal-roots.ab" \
        --no-cache -o "$output_directory/literal"
    if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
        ir="$output_directory/literal.ll"
        [[ $(grep -c '^define internal void @abla_array_create_shared(' "$ir") == 1 ]]
        for count in 2 3; do
            grep -Eq "call void @abla_array_create_shared\\(.*i64 $count\\)" "$ir" ||
                { echo "array literal: missing shared call for $count elements" >&2; exit 1; }
        done
    fi
    status=0
    ABLA_GC_STRESS=1 "$output_directory/literal" || status=$?
    [[ $status == 42 ]] || { echo "array literal under GC stress exited $status" >&2; exit 1; }
)

# An empty array is made by one function that returns its address: natively in every profile, also under GC stress and with
# freed memory poisoned, and on WebAssembly.
(
    unset ABLA_TEST_FAST_BUILDS
    for profile in release fast o1; do
        flags=()
        [[ $profile == release ]] || flags=(--"$profile")
        for case in empty empty-limit; do
            ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$project_root/tests/cases/arrays-dense/$case.ab" --no-cache \
                -o "$output_directory/$case-$profile" ${flags[@]+"${flags[@]}"}
        done
        for setting in ABLA_GC_STRESS=0 ABLA_GC_STRESS=1 ABLA_GC_POISON=1; do
            status=0
            env "$setting" "$output_directory/empty-$profile" || status=$?
            [[ $status == 42 ]] || { echo "empty arrays ($profile, $setting): check $status failed" >&2; exit 1; }
        done
        status=0
        "$output_directory/empty-limit-$profile" > "$output_directory/limit.out" 2>&1 || status=$?
        [[ $status == 101 ]] && grep 'memory limit exceeded' "$output_directory/limit.out" > /dev/null ||
            { echo "empty arrays ($profile): over the limit exited $status" >&2; exit 1; }
    done
    ir="$output_directory/empty-release.ll"
    grep 'call i64 @abla_array_empty()' "$ir" > /dev/null || { echo "empty arrays: no call of their own function" >&2; exit 1; }
    ! grep -E 'call void @abla_array_create(_shared)?\(.*i64 0\)' "$ir" > /dev/null ||
        { echo "empty arrays: made by the general function" >&2; exit 1; }
    cd "$project_root"
    "$compiler" build tests/cases/arrays-dense/wasm.ab -o "$output_directory/wasm-driver" --no-cache
    "$output_directory/wasm-driver"
    if command -v node > /dev/null 2>&1; then runner=node; else runner=bun; fi
    output=$("$runner" "$project_root/tests/cases/object-layout/run.mjs" "$output_directory/empty.wasm")
    [[ $output == 42 ]] || { echo "empty arrays (WebAssembly): check $output failed" >&2; exit 1; }
)
echo "empty arrays: one function makes them, 24 bytes each, on the heap and in regions"

"$compiler" build "$project_root/tests/cases/modules/arrays-dense.ab" \
    -o "$output_directory/program"
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1
echo "dense arrays: numbers and bools in 8-byte words, boxed on demand"

# A class field store preserves the array’s shape. Replacing an element and
# growing the same array through a mutable borrow must invalidate that lookup.
"$compiler" build "$project_root/tests/cases/arrays-dense/class-fields.ab" \
    --no-cache -o "$output_directory/class-fields"
status=0
"$output_directory/class-fields" || status=$?
[[ $status == 42 ]] || exit 1

# A loop that appends to the array it reads keeps reading its current header (tests/cases/arrays-dense/append-reading.ab),
# and the boxed reader (strings, never stored densely) gives each element, while arrays, a type parameter, any and a
# nullable keep the general reader (boxed-reader.ab): every profile, with and without collector stress, and a boxed
# read out of bounds still panics.
for profile in release fast o1; do
    flags=()
    [[ $profile == release ]] || flags=(--"$profile")
    for case in append-reading boxed-reader; do
        "$compiler" build "$project_root/tests/cases/arrays-dense/$case.ab" \
            --no-cache -o "$output_directory/$case-$profile" "${flags[@]}"
        for stress in 0 1; do
            status=0
            ABLA_GC_STRESS=$stress "$output_directory/$case-$profile" || status=$?
            [[ $status == 42 ]] || { echo "arrays dense: $case ($profile, stress $stress) exited $status" >&2; exit 1; }
        done
    done
    status=0
    "$output_directory/boxed-reader-$profile" past > "$output_directory/past-$profile.out" 2>&1 || status=$?
    [[ $status == 101 ]] && grep 'index 1 out of bounds for array of size 1' "$output_directory/past-$profile.out" > /dev/null ||
        { echo "arrays dense: a boxed read out of bounds ($profile) exited $status: $(cat "$output_directory/past-$profile.out")" >&2; exit 1; }
done
"$compiler" --emit-llvm "$project_root/tests/cases/arrays-dense/boxed-reader.ab" > "$output_directory/boxed-reader.ll"
# Each reader of strings calls the boxed reader, and each reader of class instances and interface values the one for
# addresses (tools/test-object-arrays.sh), not the general one. Readers of arrays and maps keep the general one.
cat > "$output_directory/boxed-reader.awk" <<'AWK'
BEGIN { want["joined"]; want["sumRows"]; want["areas"]; want["sides"]; want["counts"]
        use["joined"] = "boxed"; use["areas"] = use["sides"] = "object"; use["sumRows"] = use["counts"] = "general" }
NR == FNR {
    if (match($0, /^attributes #[0-9]+ = /)) {
        id = substr($0, 13, RLENGTH - 15)
        if (match($0, /"abla\.source"="[^"]+"/)) attr[id] = substr($0, RSTART + 15, RLENGTH - 16)
    }
    next
}
/^define / && /\{$/ && !inside {
    line = $0; id = ""
    while (match(line, / #[0-9]+/)) { id = substr(line, RSTART + 2, RLENGTH - 2); line = substr(line, RSTART + RLENGTH) }
    if (id != "") { inside = 1; name = attr[id]; found = "" }
}
inside {
    if (index($0, "@abla_array_get_boxed(") && !index(found, "boxed")) found = found "boxed"
    if (index($0, "@abla_array_get_object(") && !index(found, "object")) found = found "object"
    if (index($0, "@abla_array_get(") && !index(found, "general")) found = found "general"
    if ($0 == "}") {
        inside = 0
        if ((name in want) && !(name in seen)) {
            if (found != use[name]) { print name ": reads with \"" found "\", not " use[name]; bad = 1 }
            seen[name] = 1
        }
    }
}
END {
    for (n in want) if (!(n in seen)) { print n ": definition not found"; bad = 1 }
    exit bad
}
AWK
awk -f "$output_directory/boxed-reader.awk" "$output_directory/boxed-reader.ll" "$output_directory/boxed-reader.ll" ||
    { echo "arrays dense: an array is read by another reader than its element type's" >&2; exit 1; }
echo "dense arrays: reads while appending, the boxed reader for strings, the general one for arrays and maps"

# Native scalar stores and boxed-storage fallback preserve every payload bit.
for profile in release fast o1; do
    flags=()
    [[ $profile == release ]] || flags=(--"$profile")
    "$compiler" build "$project_root/tests/cases/arrays-dense/local-integers.ab" \
        --no-cache -o "$output_directory/locals-$profile" "${flags[@]}"
    for stress in 0 1; do
        for mode in read write escaped growing; do
            arguments=()
            if [[ $mode == write ]]; then arguments=(valid write)
            elif [[ $mode == escaped || $mode == growing ]]; then arguments=("$mode"); fi
            status=0
            ABLA_GC_STRESS=$stress "$output_directory/locals-$profile" "${arguments[@]}" || status=$?
            [[ $status == 42 ]] || exit 1
        done
    done
    for mode in negative upper empty; do
        index=0 size=5
        if [[ $mode == negative ]]; then index=-1
        elif [[ $mode == upper ]]; then index=5
        else size=0; fi
        for action in read write; do
            arguments=("$mode")
            [[ $action == read ]] || arguments+=(write)
            status=0
            "$output_directory/locals-$profile" "${arguments[@]}" \
                > "$output_directory/trap.out" 2> "$output_directory/trap.err" || status=$?
            [[ $status == 101 ]] || { cat "$output_directory/trap.err"; exit 1; }
            IFS= read -r message < "$output_directory/trap.err"
            [[ $message == "panic: index $index out of bounds for array of size $size" ]] || exit 1
        done
    done
    "$compiler" build "$project_root/tests/cases/modules/scalar-array-setters.ab" \
        --no-cache -o "$output_directory/scalars-$profile" "${flags[@]}"
    for stress in 0 1; do
        status=0
        ABLA_GC_STRESS=$stress "$output_directory/scalars-$profile" || status=$?
        [[ $status == 42 ]] || exit 1
    done
    "$compiler" build "$project_root/tests/cases/modules/scalar-array-set-trap.ab" \
        --no-cache -o "$output_directory/trap-$profile" "${flags[@]}"
    for kind in i64 u8 bool f64 f32 read-f64; do
        for bound in upper negative; do
            arguments=("$kind")
            index=2
            if [[ $bound == negative ]]; then arguments+=(negative); index=-1; fi
            status=0
            "$output_directory/trap-$profile" "${arguments[@]}" \
                > "$output_directory/trap.out" 2> "$output_directory/trap.err" || status=$?
            [[ $status == 101 ]] || { cat "$output_directory/trap.err"; exit 1; }
            IFS= read -r message < "$output_directory/trap.err"
            [[ $message == "panic: index $index out of bounds for array of size 2" ]] || exit 1
        done
    done
done
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build \
        "$project_root/tests/cases/scalar-array-setters/staged.ab" \
        --no-cache -o "$output_directory/staged-$mode"
    status=0
    "$output_directory/staged-$mode" || status=$?
    [[ $status == 42 ]] || exit 1
done

"$compiler" --emit-llvm "$project_root/tests/cases/modules/scalar-array-setters.ab" \
    > "$output_directory/scalars.ll"
cat > "$output_directory/scalars.awk" <<'AWK'
# Direct scalar stores need at most one value slot. A compound store also evaluates a read and addition.
BEGIN {
    split("I64 Bool F64 F32 I8 U8 Char I16 U16 I32 U32 U64", kinds)
    for (i in kinds) want["scalar" kinds[i] "Store"]
    want["scalarCompound"]
}
NR == FNR {
    if (match($0, /^attributes #[0-9]+ = /)) {
        id = substr($0, 13, RLENGTH - 15)
        if (match($0, /"abla\.source"="[^"]+"/)) {
            s = substr($0, RSTART + 15, RLENGTH - 16)
            attr[id] = s
        }
    }
    next
}
/^define / && /\{$/ && !inside {
    line = $0; id = ""
    while (match(line, / #[0-9]+/)) { id = substr(line, RSTART + 2, RLENGTH - 2); line = substr(line, RSTART + RLENGTH) }
    if (id != "") { inside = 1; name = attr[id]; hasword = 0; hasgeneric = 0; slots = 0 }
}
inside {
    if (index($0, "call void @abla_array_set_word(i64 ")) hasword = 1
    if (index($0, "call void @abla_array_set(")) hasgeneric = 1
    rest = $0
    while (match(rest, /alloca %AblaValue([^A-Za-z0-9_]|$)/)) { slots++; rest = substr(rest, RSTART + RLENGTH) }
    if ($0 == "}") {
        inside = 0
        if ((name in want) && !(name in seen)) {
            if (!hasword) { print name ": no word store"; bad = 1 }
            if (hasgeneric) { print name ": generic store call"; bad = 1 }
            if (slots > (name == "scalarCompound" ? 3 : 1)) { print name ": " slots " value slots"; bad = 1 }
            seen[name] = 1
        }
    }
}
END {
    for (n in want) if (!(n in seen)) { print n ": definition not found"; bad = 1 }
    exit bad
}
AWK
awk -f "$output_directory/scalars.awk" "$output_directory/scalars.ll" "$output_directory/scalars.ll" || { echo 'scalar arrays: scalar store lowering guard failed' >&2; exit 1; }
echo "scalar arrays: native words, exact float bits, boxed fallback, checked bounds and staged stores"

copy_source="$project_root/tests/cases/arrays-dense/copy.ab"
"$compiler" --emit-llvm "$copy_source" > "$output_directory/copy.ll"
copies=$(awk '
    /call void @llvm\.memmove.*%dense\.array\.element/ { copies++ }
    END { print copies + 0 }
' "$output_directory/copy.ll")
[[ $copies == 2 ]] || { echo "dense array copy: expected two guarded word transfers, found $copies" >&2; exit 1; }
for profile in release fast; do
    flags=()
    [[ $profile == release ]] || flags=(--fast)
    "$compiler" build "$copy_source" --no-cache -o "$output_directory/copy-$profile" "${flags[@]}"
    for stress in 0 1; do
        status=0
        ABLA_GC_STRESS=$stress "$output_directory/copy-$profile" || status=$?
        [[ $status == 42 ]] || exit 1
    done
    for mode in negative destination source shift-bound; do
        case $mode in
            negative) index=-1 size=3 ;;
            destination) index=2 size=2 ;;
            source) index=3 size=3 ;;
            shift-bound) index=4 size=4 ;;
        esac
        status=0
        "$output_directory/copy-$profile" "$mode" > "$output_directory/trap.out" \
            2> "$output_directory/trap.err" || status=$?
        [[ $status == 101 ]] || { cat "$output_directory/trap.err"; exit 1; }
        IFS= read -r message < "$output_directory/trap.err"
        [[ $message == "panic: index $index out of bounds for array of size $size" ]] || exit 1
    done
done
echo "dense array copy: guarded copy, overlapping left shift, boxed fallback and bounds diagnostics"

# A short left row must take the original loop, not trap at the guard.
# In "earlier" it is the right row that fails first.
(
    unset ABLA_TEST_FAST_BUILDS
    row="$output_directory/guarded-row"
    cat > "$row.ab" <<'AB'
import "abla/io"
import "abla/float/text"
import "abla/process/arguments"
import "abla/process/exit"
import "abla/fs"
fun dot(a: array<array<f64>>, b: array<array<f64>>, count: int, j: int): f64 {
    val size = count
    val row = a[0]
    var sum = 0.0
    var k = 0
    while (k < size) {
        sum = sum + row[k] * b[k][j]
        k = k + 1
    }
    sum
}
fun worker(): void {
    val job = thread { 42 }
    if (await job != 42) exit(1)
}
fun main: int {
    val mode = processArgument(0)
    if (mode == "file" && !path(processArgument(1)).readTextResult().succeeded) exit(2)
    if (mode == "before") worker()
    println("before")
    val v = when (mode) {
        "empty" -> dot([[]], [], 0, 0)
        "negative" -> dot([[]], [], -1, 0)
        "one" -> dot([[1.0]], [[3.0]], 1, 0)
        "short0" -> dot([[]], [], 1, 0)
        "short1" -> dot([[1.0]], [[1.0], [3.0]], 2, 0)
        "short2" -> dot([[1.0, 2.0]], [[1.0], [3.0], [5.0]], 3, 0)
        "right" -> dot([[1.0, 2.0]], [[1.0], []], 2, 0)
        "earlier" -> dot([[1.0]], [[], [3.0]], 2, 0)
        "outer" -> dot([[1.0, 2.0]], [[2.0]], 2, 0)
        "badcol" -> dot([[1.0]], [[3.0]], 1, -1)
        else -> dot([[1.0, 2.0, 3.0]], [[1.0], [3.0]], 2, 0)
    }
    if (mode == "after") worker()
    println("$v")
    0
}
AB
    ABLA_DEBUG=0 ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$row.ab" --no-cache -o "$row"
    if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
        grep -Fq 'row.direct = load i64' "$row.ll" || { echo "missing guarded read"; exit 1; }
        grep -Fq 'br i1 %row.shared, label %source.label' "$row.ll" ||
            { echo "missing worker veto"; exit 1; }
    fi
    for mode in empty negative one extra file before after; do
        case $mode in
            empty|negative) value=0 ;;
            one) value=3 ;;
            *) value=7 ;;
        esac
        "$row" "$mode" "$row.ab" > "$row.out"
        printf 'before\n%s\n' "$value" | diff -u - "$row.out"
    done
    for mode in short0 short1 short2 right earlier outer badcol; do
        column=30
        case $mode in
            short*) index=${mode#short} size=${mode#short} column=21 ;;
            right|earlier) index=0 size=0 ;;
            outer) index=1 size=1 ;;
            badcol) index=-1 size=1 ;;
        esac
        status=0
        "$row" "$mode" > "$row.out" 2> "$row.err" || status=$?
        [[ $status == 101 ]] || { echo "$mode exited $status"; exit 1; }
        printf 'before\n' | diff -u - "$row.out"
        printf 'panic: index %s out of bounds for array of size %s\nat guarded-row.ab:12:%s\n' \
            "$index" "$size" "$column" | diff -u - "$row.err"
    done
)
echo "dense rows: guarded reads, worker fallback and original failure order"

# The list of rows is checked once before such a loop too. Lists that are boxed, too short, the same as the left one, inside another
# list or changed by the loop, and random shapes: the same values, or the same panic at the same element.
(
    unset ABLA_TEST_FAST_BUILDS
    lists="$output_directory/row-list"
    mkdir -p "$lists/stdlib"
    cp -R "${ABLA_STDLIB:-$project_root/stdlib}/." "$lists/stdlib"
    mkdir -p "$lists/stdlib/abla/runtime/fixtures/box"
    cp "$project_root/tests/cases/arrays-dense/row-list/box.ab" "$lists/stdlib/abla/runtime/fixtures/box/entry.ab"
    cp "$project_root/tests/cases/arrays-dense/row-list/main.ab" "$lists/row-list.ab"
    ABLA_STDLIB="$lists/stdlib" ABLA_DEBUG=0 ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$lists/row-list.ab" --no-cache -o "$lists/program"
    if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
        reads=$(grep -c 'list.direct[0-9]* = load i64' "$lists/program.ll" || true)
        [[ $reads == 3 ]] || { echo "$reads guarded reads of a list of rows, not 3"; exit 1; }
    fi
    while read -r mode line expected; do
        status=0
        "$lists/program" "$mode" > "$lists/out" 2> "$lists/err" || status=$?
        if [[ $line == - ]]; then
            [[ $status == 0 ]] || { echo "$mode exited $status"; cat "$lists/err"; exit 1; }
            printf 'before\n%s\n' "$expected" | diff -u - "$lists/out"
        else
            [[ $status == 101 ]] || { echo "$mode exited $status"; exit 1; }
            printf 'before\n' | diff -u - "$lists/out"
            printf 'panic: index %s out of bounds for array of size %s\nat row-list.ab:%s\n' $expected "$line" | diff -u - "$lists/err"
        fi
    done <<'MODES'
random - 0
none - 0 0
same - 10
boxed - 12.5
boxed-past 15:30 3 3
past 15:30 2 2
same-past 15:30 1 1
uneven 15:30 1 1
deep - 14
deep-past 28:30 2 2
fixed - 11
fixed-past 80:30 5 2
swapped - 1
swapped-past 94:30 1 1
replaced - 34
replaced-past 54:30 2 2
cut 66:30 2 2
MODES
)
echo "lists of rows: checked once, with the same values and panics"
