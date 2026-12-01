#!/usr/bin/env bash
# A read of a `by lazy` value after the first is a check and a load: the claim of the first computation, the body's call
# and the panic for a read inside its own body are in one function of their own, kept out of line (@noinline), which
# every read does not call. In the emitted IR of a program that reads a lazy value, AblaLazy.getValue does not call
# runtimeMemoryOnceClaim, and lazyFirstValue is noinline. (Before, that code was in getValue, which every read calls: with
# its generic field reads, about 40 instructions more a read than the check and load, +2.6% on the HPACK tables'
# reads, docs/design/by-lazy.md "Cost".)
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
t=$(mktemp -d "$project_root/build/lazy-read-ir.XXXXXX")
trap 'rm -rf -- "$t"' EXIT
export ABLA_SYSROOT=$project_root
cat > "$t/main.ab" <<'ABLA'
fun build(): array<int> = [3, 5, 7]

val table: array<int> by lazy { build() }

fun main(): int = table[0] + table[1] + table[2] + table[0] + table[1] - 8
ABLA
"$compiler" --emit-llvm "$t/main.ab" > "$t/main.ll" 2> "$t/main.err" || {
    echo "lazy read IR: --emit-llvm failed: $(head -c 300 "$t/main.err" | tr '\n' ' ')" >&2
    exit 1
}
# lazyFirstValue's function is noinline; and AblaLazy's getValue, which every read calls, does not call the claim of the
# first computation itself (runtimeMemoryOnceClaim): that is out of line. The attribute groups name each function's source.
grep '^attributes #[0-9]* = .*"abla.source"="lazyFirstValue[^"]*"' "$t/main.ll" | grep ' noinline ' > /dev/null || {
    echo 'lazy read IR: lazyFirstValue is not a noinline function, so every read calls the first computation' >&2
    exit 1
}
group=$(grep 'abla.source"="runtimeMemoryOnceClaim"' "$t/main.ll" | head -1 | sed 's/^attributes #\([0-9]*\) .*/\1/')
claim=$(grep "^define.* #$group {" "$t/main.ll" | sed 's/.*@\(abla_fn_[0-9_a-z]*\)(.*/\1/' | head -1)
getter=$(grep '^attributes #[0-9]* = .*"abla.source"="AblaLazy__abla_generic_[a-z0-9_]*_getValue"' "$t/main.ll" | head -1 | sed 's/^attributes #\([0-9]*\) .*/\1/')
[[ -n $group && -n $claim && -n $getter ]] || {
    echo 'lazy read IR: the IR of a program that reads a lazy value has no claim function or no AblaLazy.getValue' >&2
    exit 1
}
if awk -v f="$claim" -v g="$getter" '
    /^define/ { inside = (index($0, " #" g " {") > 0) }
    inside && index($0, "call ") && index($0, "@" f "(") { found = 1 }
    END { exit found ? 0 : 1 }' "$t/main.ll"; then
    echo 'lazy read IR: AblaLazy.getValue claims the first computation itself, so every read pays for that code' >&2
    exit 1
fi
status=0
"$compiler" build "$t/main.ab" -o "$t/main" --fast --no-cache > "$t/build.log" 2>&1 || status=1
if [[ $status -eq 0 ]]; then "$t/main" || status=$?; else status=99; fi
[[ $status -eq 15 ]] || { echo "lazy read IR: the program exited $status, not 15" >&2; exit 1; }
echo 'lazy read IR: the first computation of a lazy value is in one noinline function, and the program reads it right'
