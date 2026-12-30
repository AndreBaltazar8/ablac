#!/usr/bin/env bash
# A hook (an `@exportLocal` or `@export` name) has one definer in a program. When a second declaration repeats a name, the error names the first one:
# `note: the export name "..." is already exported by `<function>`` and its place (`= note: `<function>` is declared at <file>:<line>:<column>`), with the
# place of the second declaration under the error itself. Checks, with the compiler under test:
#   1. two modules each define @exportLocal("abla_dup"): E_EXPORT_ANNOTATION, the note naming the first definer and the line of it in its module;
#   2. the same for @export (a global symbol);
#   3. a single definer builds and runs (the mutation check of 1 and 2: nothing is reported for a unique name).
# Usage: tools/test-export-duplicate.sh [compiler]       (default build/ablac)
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
out=$root/build/export-duplicate
rm -rf "${out:?}"
mkdir -p "$out"
fail() { echo "export-duplicate: $1" >&2; [[ ! -f ${2:-} ]] || cat "$2" >&2; exit 1; }
for kind in exportLocal export; do
    dir=$out/$kind
    mkdir -p "$dir"
    cat > "$dir/first.ab" <<ABLA
// a comment line, so the definer is not on line 1

@$kind("abla_dup")
fun firstDefinition(recv: int): bool = recv == 1
ABLA
    cat > "$dir/main.ab" <<ABLA
import "./first.ab"
noescape extern:"c" fun abla_dup(recv: int): bool
@$kind("abla_dup")
fun secondDefinition(recv: int): bool = recv == 2
fun main: int = if (abla_dup(2)) 0 else 1
ABLA
    if "$compiler" build "$dir/main.ab" -o "$dir/main.bin" --fast --no-cache > "$dir/main.log" 2>&1; then fail "$kind: two definers of one name built" "$dir/main.log"; fi
    grep -F 'error[E_EXPORT_ANNOTATION]: @'"$kind"' on `secondDefinition`' "$dir/main.log" > /dev/null || fail "$kind: not the E_EXPORT_ANNOTATION error" "$dir/main.log"
    grep -F 'is already exported by `firstDefinition`' "$dir/main.log" > /dev/null || fail "$kind: the error does not name the first definer" "$dir/main.log"
    grep -E '= note: `firstDefinition` is declared at .*first\.ab:3:1' "$dir/main.log" > /dev/null || fail "$kind: the first definer's place (first.ab:3:1) is not shown" "$dir/main.log"
    grep -E -- '--> .*main.ab:3:1' "$dir/main.log" > /dev/null || fail "$kind: the second definer's own place (main.ab:3:1) is not shown" "$dir/main.log"
done
# Import both definers in either order. The earlier function in each file
# lengthens the parsed source under an alias, before the exported declaration.
for kind in exportLocal export; do
    for mode in direct alias; do
        dir=$out/$kind-$mode
        mkdir -p "$dir"
        for name in a b; do
            cat >"$dir/$name.ab" <<ABLA
fun before$name(): int = 0

@$kind("abla_dup")
fun ${name}Definition(recv: int): bool = recv == 1
ABLA
        done
        # Both declarations start after the blank line and end before the final LF.
        end=$(($(wc -c <"$dir/a.ab") - 1))
        for order in a b ab ba; do
            first=${order:0:1}
            second=${order:1}
            log=$dir/$order.log
            {
                for name in "$first" "$second"; do
                    [[ -n $name ]] || continue
                    suffix=""
                    if [[ $mode == alias ]]; then suffix=" as mod$name"; fi
                    echo "import \"$name.ab\"$suffix"
                done
                echo 'noescape extern:"c" fun abla_dup(recv: int): bool'
                echo 'fun main: int = if (abla_dup(1)) 0 else 1'
            } >"$dir/main.ab"
            status=0
            "$compiler" build "$dir/main.ab" -o "$dir/$order.bin" --fast --no-cache >"$log" 2>&1 || status=$?
            if [[ -z $second ]]; then
                [[ $status == 0 ]] && "$dir/$order.bin" || fail "$kind $mode $order: single definer failed" "$log"
                continue
            fi
            [[ $status == 1 && $(grep -c '^error\[' "$log") == 1 ]] &&
                grep -q '^error\[E_EXPORT_ANNOTATION\]' "$log" &&
                grep -Fxq "source[semantic]:$dir/$second.ab:24:$end" "$log" &&
                grep -Fxq "  --> $dir/$second.ab:3:1" "$log" &&
                grep -Fxq "source[also-exported:${first}Definition]:$dir/$first.ab:24:$end" "$log" &&
                grep -Fxq "  = note: \`${first}Definition\` is declared at $dir/$first.ab:3:1" "$log" ||
                fail "$kind $mode $order: wrong duplicate export locations" "$log"
        done
    done
done
# One definer: no error.
mkdir -p "$out/single"
cat > "$out/single/main.ab" <<'ABLA'
noescape extern:"c" fun abla_one(recv: int): bool
@exportLocal("abla_one")
fun onlyDefinition(recv: int): bool = recv == 2
fun main: int = if (abla_one(2)) 0 else 1
ABLA
"$compiler" build "$out/single/main.ab" -o "$out/single/main.bin" --fast --no-cache > "$out/single/main.log" 2>&1 || fail "single: a unique name did not build" "$out/single/main.log"
"$out/single/main.bin" || fail "single: the program returned non-zero"
echo "export-duplicate: a repeated export name names its first definer and its place, for @exportLocal and @export; a unique name builds"

# Three distinct refusals used to all blame the name or signature.
refused_export() {
    local expected=$1
    cat > "$out/refused.ab"
    if "$compiler" build "$out/refused.ab" --emit shared-library -o "$out/refused.so" > "$out/refused.log" 2>&1; then
        fail "invalid export compiled" "$out/refused.log"
    fi
    [[ $(grep -c "^error\[" "$out/refused.log") == 1 ]] &&
        grep -F 'error[E_EXPORT_ANNOTATION]' "$out/refused.log" >/dev/null &&
        grep -F "$expected" "$out/refused.log" >/dev/null ||
        fail "expected $expected" "$out/refused.log"
}
refused_export 'Write `@export("my_function")`' <<'ABLA'
@export
fun run(n: int): int = n
ABLA
refused_export 'Use ASCII letters, digits and underscores' <<'ABLA'
@export(["valid", "bad-name"])
fun run(n: int): int = n
ABLA
refused_export 'Call `transform` directly in the exported function' <<'ABLA'
fun helper(f: (int) -> int): int = f(3)
@export("run")
fun run(transform: (int) -> int): int = helper(transform)
ABLA

# ELF runtime definitions are also present in development builds. A
# user export used to replace them there and abort llc under optimization.
if [[ $(uname -s) == Linux ]]; then
    for name in strlen memcpy; do
        cat > "$out/collision.ab" <<ABLA
// The annotation is on line 2.
@export("$name")
fun identity(x: int): int = x
fun main {}
ABLA
        for mode in check 'build --fast' build; do
            if "$compiler" $mode "$out/collision.ab" > "$out/log" 2>&1; then
                fail "$mode accepted $name"
            fi
            grep -Fq "error[E_EXPORT_ANNOTATION]: \`$name\` is already defined by Abla's runtime on this target. Export it under another name." "$out/log" &&
                grep -Eq '^  --> .*collision.ab:2:' "$out/log" || fail "$mode $name" "$out/log"
        done
        # A plain object leaves this symbol to its eventual linker.
        "$compiler" build "$out/collision.ab" --emit object -o "$out/$name.o"
    done
    cat > "$out/private.ab" <<'ABLA'
private fun memcpy(x: int): int = x
fun main: int = memcpy(19)
ABLA
    for mode in 'build --fast' build; do
        "$compiler" $mode "$out/private.ab" -o "$out/program"
        status=0
        "$out/program" || status=$?
        [[ $status == 19 ]] || fail "$mode: private memcpy returned $status"
    done
fi
