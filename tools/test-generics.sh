#!/usr/bin/env bash
# Generic functions, extensions and classes (src/generics.ab): the cases compute
# what they should built ahead of time and under `ablac run`, private
# generics and a strict-imports package's work, each misuse is
# the error it should be (naming the instance where one is at fault), and an
# edit to a generic's body rebuilds its instances with the build cache.
set -euo pipefail
compiler=${1:-build/ablac}
# The incremental case builds from another directory: keep a relative compiler
# path pointing where it did.
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cases=$project_root/tests/cases/generics
output_directory=$project_root/build/generics
mkdir -p "$output_directory"

run() { # program...
    local status
    set +e
    ABLA_MAX_SECONDS=120 "$project_root/tools/run-limited.sh" "$@" 2>&1
    status=$?
    set -e
    echo "status $status"
}

# Built under each compile-time evaluator: `#` code runs per instance.
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build "$cases/main.ab" -o "$output_directory/generics" --no-cache
    output=$(run "$output_directory/generics")
    [[ $output == $'generics: 0 failed\nstatus 42' ]] ||
        { echo "generics ($mode): $output" >&2; exit 1; }
done
# The same cases as fast (development) code, which the loop above does not build.
"$compiler" build "$cases/main.ab" -o "$output_directory/generics-fast" --no-cache --fast
output=$(run "$output_directory/generics-fast")
[[ $output == $'generics: 0 failed\nstatus 42' ]] ||
    { echo "generics (--fast): $output" >&2; exit 1; }
output=$(run "$compiler" run "$cases/main.ab")
[[ $output == $'generics: 0 failed\nstatus 42' ]] ||
    { echo "generics (ablac run): $output" >&2; exit 1; }

# These user functions overload transitive imports. The generic probe
# must type their calls as the later overload resolution does.
"$compiler" check "$cases/own-result.ab"
"$compiler" build "$cases/own-result.ab" -o "$output_directory/own-result" --fast
output=$(run "$output_directory/own-result")
[[ $output == "status 0" ]] ||
    { echo "generics, own result: $output" >&2; exit 1; }

# A callback lent a container to change: `FnMut(var: array<int>)` was not the type of `{ var xs -> … }`.
"$compiler" build "$cases/callback-var-container.ab" -o "$output_directory/callback-var-container" --fast
output=$(run "$output_directory/callback-var-container")
[[ $output == "status 42" ]] ||
    { echo "generics, callback with a var container: $output" >&2; exit 1; }

# Direct imports and explicit re-exports select the same visible overloads.
for module in tools bridge; do
    source_file="$cases/imported-result/$module-main.ab"
    "$compiler" check "$source_file"
    "$compiler" build "$source_file" -o "$output_directory/$module-main" --fast
    output=$(run "$output_directory/$module-main")
    [[ $output == "status 0" ]] ||
        { echo "generics, $module result: $output" >&2; exit 1; }
done
if "$compiler" check "$cases/imported-result/ambiguous.ab" 2>"$output_directory/ambiguous.err"; then
    echo "generics: accepted two equally good imports" >&2
    exit 1
fi
grep -F 'error[E_IMPORT_UNQUALIFIED_AMBIGUOUS]' "$output_directory/ambiguous.err" |
    grep -F 'tools.ab' | grep -F 'other.ab' >/dev/null

# A private generic stays its module's (another module's public generic of
# the same name is another generic), and is private there; a strict-imports
# package's generic sees its own module's imports wherever it is used.
"$compiler" build "$cases/private/main.ab" -o "$output_directory/private" --no-cache
output=$(run "$output_directory/private")
[[ $output == $'4 lib 2 s! 2 main\nstatus 42' ]] ||
    { echo "generics, private: $output" >&2; exit 1; }
set +e
log=$("$compiler" build "$cases/private/use-private.ab" -o "$output_directory/use-private" --no-cache 2>&1)
status=$?
set -e
[[ $status != 0 && $log == *"name.private:cached:"* ]] ||
    { echo "generics, private use: $log" >&2; exit 1; }
set +e
log=$("$compiler" build "$cases/private/use-private-extension.ab" -o "$output_directory/use-private" --no-cache 2>&1)
status=$?
set -e
[[ $status != 0 && $log == *"name.private:array:i64.lastOne:"* ]] ||
    { echo "generics, private extension use: $log" >&2; exit 1; }
"$compiler" build "$cases/strict/main.ab" -o "$output_directory/strict" --no-cache
output=$(run "$output_directory/strict")
[[ $output == $'<3> <s> 2\nstatus 42' ]] ||
    { echo "generics, strict imports: $output" >&2; exit 1; }

# Rebuild the stable prefix on every discovery round and compare all symbol fields.
ABLA_GENERIC_SYMBOL_CHECK=1 "$compiler" --emit-llvm --offline "$cases/main.ab" >/dev/null

# A copied generic call's mark (byte 0x1e on the call's text) is dropped from
# calls alone: a string literal holding that byte keeps it and what follows,
# in a program with a copied call and in one without.
expected='3 5 3 3 3 1 3 4 13 32 | 30 98 30 100 30 49 30 30 30 119 30 30 116 30 | true'
for program in with-copy without-copy; do
    # Compare the duplicate-key gate to full marking, including copied defaults.
    ABLA_GENERIC_COPY_CHECK=1 "$compiler" --emit-llvm --offline "$cases/copy-mark/$program.ab" >/dev/null
    for flags in "" --fast; do
        "$compiler" build "$cases/copy-mark/$program.ab" -o "$output_directory/copy-mark-$program" --no-cache $flags
        output=$(run "$output_directory/copy-mark-$program")
        [[ $output == "$expected | x"*$'\nstatus 42' ]] ||
            { echo "generics, copy mark in literals ($program $flags): $output" >&2; exit 1; }
    done
done

# The compiler API: instances listed, type arguments read, and an instance
# made because a transform asked for it (under each evaluator).
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build "$cases/api/main.ab" -o "$output_directory/api" --no-cache
    output=$(run "$output_directory/api")
    [[ $output == $'1 2 true\n Box<string> Box<i64> | first<Square> first<i64> | Box<i64>: i64 | true: Square string bool | Box<i64> true\nstatus 42' ]] ||
        { echo "generics, compiler API ($mode): $output" >&2; exit 1; }
done

# `compiler.instantiate` from a `#` site: the instance is made for the next
# round of lowering; a site that never settles stops after 8 rounds.
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build "$cases/rounds/made.ab" -o "$output_directory/made" --no-cache
    output=$(run "$output_directory/made")
    [[ $output == $'1 Box<string> true true 2\nstatus 42' ]] ||
        { echo "generics, instantiate from # ($mode): $output" >&2; exit 1; }
    set +e
    log=$(ABLA_COMPILE_EVAL=$mode "$compiler" build "$cases/rounds/fixpoint.ab" -o "$output_directory/fixpoint" --no-cache 2>&1)
    status=$?
    set -e
    [[ $status != 0 && $log == *"E_COMPILE_EDIT_FIXPOINT"* &&
       $log == *"instantiate \`"*"fixpoint.ab:Box<Box<"*"(round 8: "*"fixpoint.ab:"* ]] ||
        { echo "generics, instantiation fixpoint ($mode): $log" >&2; exit 1; }
done

# Each error case, against its lines in expected.txt.
expected_file=$cases/errors/expected.txt
for source in "$cases"/errors/*.ab; do
    name=$(basename "$source" .ab)
    expected=$(awk -v name="$name" '
        /^[a-z-]+$/ { current = $0; next }
        current == name { print }' "$expected_file")
    set +e
    log=$("$compiler" --diagnostic-format=legacy build "$source" -o "$output_directory/error-$name" --no-cache 2>&1)
    status=$?
    set -e
    [[ $status != 0 ]] || { echo "generics: errors/$name built" >&2; exit 1; }
    actual=$(grep -E '^(error|context)\[' <<< "$log" || true)
    [[ $actual == "$expected" ]] ||
        { printf 'generics: errors/%s:\nexpected:\n%s\ngot:\n%s\n' "$name" "$expected" "$log" >&2; exit 1; }
done

# A class's generic method keeps its class's name in debug information (and
# so in traces): `<module>.Sack.remap`, not the extension it is made into.
# LLVM's line-tables-only DWARF has an abstract subprogram for the inlined
# release method, but may omit subprogram DIEs for non-inlined fast methods.
ABLA_TEST_FAST_BUILDS=0 "$compiler" build "$cases/methods-label.ab" -o "$output_directory/methods-label.o" \
    --emit object -g --no-cache
llvm-dwarfdump --debug-info "$output_directory/methods-label.o" > "$output_directory/methods-label.dwarf"
grep -Fq '"methods-label.Sack.remap"' "$output_directory/methods-label.dwarf" ||
    { echo "generics: a generic method's instance isn't named Sack.remap in debug information" >&2; exit 1; }

# Fast code keeps the method out of line: symbolization must report its class
# and its declaration line even when LLVM emits no DW_TAG_subprogram for it.
"$compiler" build "$cases/methods-label.ab" -o "$output_directory/methods-label-fast.o" \
    --emit object --fast -g --no-cache
method_address=$(llvm-nm --defined-only "$output_directory/methods-label-fast.o" |
    awk '!found && ($3 == "methods-label.Sack.remap" || $3 == "_methods-label.Sack.remap") { print "0x" $1; found = 1 }')
[[ -n $method_address ]] || { echo 'generics: fast generic method symbol is missing' >&2; exit 1; }
llvm-symbolizer --obj="$output_directory/methods-label-fast.o" --functions=linkage "$method_address" > "$output_directory/methods-label-fast.symbolized"
grep -Exq '_?methods-label\.Sack\.remap' "$output_directory/methods-label-fast.symbolized" &&
    grep -Eq 'methods-label\.ab:3(:[0-9]+)?$' "$output_directory/methods-label-fast.symbolized" ||
    { echo 'generics: fast generic method did not symbolize to its declaration' >&2; cat "$output_directory/methods-label-fast.symbolized" >&2; exit 1; }

# The incremental case, built with the build cache before and after the edit.
work=$output_directory/incremental
rm -rf "$work"
mkdir -p "$work"
cp "$cases/incremental/main.ab" "$cases/incremental/library.ab" "$work/"
incremental() { # expected output
    (cd "$work" && "$compiler" build main.ab -o program > build.log 2>&1) ||
        { cat "$work/build.log" >&2; exit 1; }
    local output
    output=$(run "$work/program")
    [[ $output == "$1"$'\nstatus 0' ]] ||
        { echo "generics, incremental: $output" >&2; exit 1; }
}
incremental $'first 1\n2'
cp "$cases/incremental/library-edited.ab" "$work/library.ab"
incremental $'second 1\n3'

# A constructor in a lambda can bind an open interface result. Where the
# interface is ambiguous or its arguments are missing, do not guess.
for name in main same-name; do
    "$compiler" build "$cases/callback/$name.ab" -o "$output_directory/callback-$name" --no-cache
    output=$(run "$output_directory/callback-$name")
    [[ $output == 'status 42' ]] ||
        { echo "generics, callback $name: $output" >&2; exit 1; }
done
for name in ambiguous err conflict overload reverse; do
    log="$output_directory/callback-$name.err"
    if "$compiler" --emit-llvm "$cases/callback/$name.ab" > /dev/null 2>"$log"; then
        echo "generics: callback $name unexpectedly compiled" >&2
        exit 1
    fi
    case "$name" in
        ambiguous|err) expected='generic.cannot-infer:invoke:T' ;;
        conflict) expected='function.argument:call<string>' ;;
        overload|reverse) expected='generic.overload:choose' ;;
    esac
    grep -Fq "$expected" "$log" || { cat "$log" >&2; exit 1; }
    if [[ $name == err ]]; then
        grep -Fq 'generic.cannot-infer:Err:T' "$log" || { cat "$log" >&2; exit 1; }
    fi
done

# A class's type parameter named like a program class and bound to it: the
# lambda of a generic method or function still gets its parameter typed.
"$compiler" build "$project_root/tests/cases/generic-type-parameter-capture/main.ab" \
    -o "$output_directory/parameter-capture" --no-cache
output=$(run "$output_directory/parameter-capture")
[[ $output == $'3 10 5\nstatus 42' ]] ||
    { echo "generics, parameter named like a class: $output" >&2; exit 1; }
# (A parameter nothing binds still is cannot-infer.)
if "$compiler" build "$project_root/tests/cases/generic-type-parameter-capture/open.ab" \
    -o "$output_directory/parameter-open" --no-cache > "$output_directory/parameter-open.err" 2>&1; then
    echo "generics, an unbound parameter next to a lambda: the build succeeded" >&2; exit 1
fi
grep -qF 'generic.cannot-infer:both:R' "$output_directory/parameter-open.err" ||
    { cat "$output_directory/parameter-open.err" >&2; echo "generics: no cannot-infer for R" >&2; exit 1; }
# A parameter bound to a class named like a parameter that is still open, and the
# open parameter that has a class of its name stays an error.
"$compiler" build "$project_root/tests/cases/generic-type-parameter-capture/reverse.ab" \
    -o "$output_directory/parameter-reverse" --no-cache
output=$(run "$output_directory/parameter-reverse")
[[ $output == $'3 10 5\nstatus 42' ]] ||
    { echo "generics, a class named like an open parameter: $output" >&2; exit 1; }
if "$compiler" build "$project_root/tests/cases/generic-type-parameter-capture/open-class.ab" \
    -o "$output_directory/parameter-open-class" --no-cache > "$output_directory/parameter-open-class.err" 2>&1; then
    echo "generics, an open parameter next to a class of its name: the build succeeded" >&2; exit 1
fi
grep -qF 'generic.cannot-infer:both:R' "$output_directory/parameter-open-class.err" ||
    { cat "$output_directory/parameter-open-class.err" >&2; echo "generics: no cannot-infer for R next to class R" >&2; exit 1; }
# (A bare type parameter bound to a function type types its lambda.)
"$compiler" build "$project_root/tests/cases/generic-type-parameter-capture/bare.ab" \
    -o "$output_directory/parameter-bare" --no-cache
output=$(run "$output_directory/parameter-bare")
[[ $output == $'101\nstatus 42' ]] ||
    { echo "generics, a bare parameter bound to a function type: $output" >&2; exit 1; }

echo "generics: generic functions, extensions and classes compute what they should (built and under ablac run), private and strict-imports generics resolve, the compiler API reads and makes instances, misuses are the errors they should be, and an edited generic rebuilds its instances"
