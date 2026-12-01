#!/usr/bin/env bash
# A read of a top-level `val name: T by lazy { body }` whose type is a string, an array or a class looks at a cache global
# of its own first (ir.ab: bootstrapAddLazyCaches, bootstrapLowerLazyRead): a global load and a null test. Only a read that
# finds it null calls AblaLazy.getValue, which keeps the value there. In the emitted IR the function that reads the value
# tests the cache before its first call of getValue. (Before, every read called it: about 90 instructions a read, and
# the generic getter's field reads, against about 30 now.) The program then runs, and prints what it computes.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
t=$(mktemp -d "$project_root/build/lazy-cache-ir.XXXXXX")
trap 'rm -rf -- "$t"' EXIT
export ABLA_SYSROOT=$project_root
cat > "$t/main.ab" <<'ABLA'
import "abla/io"

class Table(val values: array<int>)

fun build(): Table = Table([1, 2, 3])

val table: Table by lazy { build() }

fun read(): int = table.values[1]

fun main(): int {
    val total = read() + read() + table.values[2]
    println("$total")
    if (total == 7) 24 else 1
}
ABLA
"$compiler" --emit-llvm "$t/main.ab" > "$t/main.ll" 2> "$t/main.err" || {
    echo "lazy cache IR: --emit-llvm failed: $(head -c 300 "$t/main.err" | tr '\n' ' ')" >&2
    exit 1
}
# AblaLazy's getValue: its attribute group (the groups name each function's source), the function that has it.
group=$(grep '^attributes #[0-9]* = .*"abla.source"="AblaLazy__abla_generic_[a-zA-Z0-9_]*_getValue"' "$t/main.ll" | head -1 | sed 's/^attributes #\([0-9]*\) .*/\1/')
[[ -n $group ]] || { echo 'lazy cache IR: no AblaLazy.getValue in the IR of a program that reads a lazy value' >&2; exit 1; }
getter=$(grep "^define.* #$group {" "$t/main.ll" | sed 's/.*@\(abla_fn_[0-9_a-z]*\)(.*/\1/' | head -1)
[[ -n $getter ]] || { echo 'lazy cache IR: getValue is not defined' >&2; exit 1; }
# Every function that calls it must test a value's tag (the cache is null or not) before its first call of it.
callers=$(awk -v g="$getter" '
    /^define/ { fn = $0; tested = 0 }
    index($0, "icmp ne i32 %scalar.tag") { tested = 1 }
    index($0, "call ") && index($0, "@" g "(") { count++; if (!tested) bad++ }
    END { printf "%d %d\n", count + 0, bad + 0 }' "$t/main.ll")
[[ ${callers% *} -gt 0 ]] || { echo 'lazy cache IR: nothing calls AblaLazy.getValue' >&2; exit 1; }
[[ ${callers#* } -eq 0 ]] || {
    echo "lazy cache IR: ${callers#* } of ${callers% *} calls of AblaLazy.getValue come before any test of the cache" >&2
    exit 1
}
status=0
"$compiler" build "$t/main.ab" -o "$t/main" --fast --no-cache > "$t/build.log" 2>&1 || status=99
output=
if [[ $status -eq 0 ]]; then output=$("$t/main") || status=$?; else status=99; fi
[[ $status -eq 24 && $output == 7 ]] || { echo "lazy cache IR: the program exited $status and printed '$output', not 24 and 7" >&2; exit 1; }
echo 'lazy cache IR: a read tests the cache before it calls getValue, and the program reads its table right'
