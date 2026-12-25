#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cat >"$dir/api.ab" <<'AB'
interface Ticket { fun cents(): int }
class Single(val cost: int): Ticket { fun cents(): int = this.cost }
class PairPass(val cost: int): Ticket { fun cents(): int = this.cost * 2 }
fun <T: Ticket> sumFare(items: array<T>): int = items[0].cents()
private fun <T> hiddenFare(x: T): T = x
AB
echo 'export import "api.ab"' >"$dir/lib.ab"
check() {
    printf '%s\n' 'import "lib.ab"' "$1" >"$dir/main.ab"
    if "$compiler" --emit-llvm "$dir/main.ab" > /dev/null 2>"$dir/error"; then
        echo "accepted invalid program: $1" >&2
        exit 1
    fi
    cat "$dir/error"
}
check 'fun main: int = sumFare([100])'
grep -F 'generic.bound:sumFare:T:i64:Ticket' "$dir/error"
grep -F '`sumFare` requires `T` to implement `Ticket`, but `int` does not.' "$dir/error"
grep -F 'help: Use a type that implements this interface for `T`.' "$dir/error"
check 'fun <T: Ticket> read(item: T): int = item.centz() + item.censt()
fun main: int = read(Single(100)) + read(PairPass(80))'
[[ $(grep -c '^error\[' "$dir/error") == 2 ]]
grep -F 'method.unknown:T.centz@' "$dir/error"
grep -F 'method.unknown:T.censt@' "$dir/error"
grep -E '^LLVM compilation failed: .*2 total error' "$dir/error"
check 'fun main: int = sumFares([Single(100)])'
grep -F 'Did you mean `sumFare`?' "$dir/error"
check 'fun main: int = hiddenFares(100)'
if grep -F 'Did you mean `hiddenFare`' "$dir/error"; then exit 1; fi
printf '%s\n' 'import "lib.ab"' 'fun main: int = sumFare([Single(100)])' >"$dir/main.ab"
"$compiler" --emit-llvm "$dir/main.ab" >/dev/null
