#!/usr/bin/env bash
# An int passed where a narrower integer is expected (a function, method or
# constructor argument) is an error at that argument, with the explicit
# conversion as the fix; an integer literal that fits converts implicitly.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/integer-narrowing"
mkdir -p "$output_directory"

"$compiler" build "$project_root/tests/cases/modules/integer-narrowing.ab" \
    -o "$output_directory/program"
set +e
"$output_directory/program"
status=$?
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/invalid-integer-narrowing.ab" \
    > "$output_directory/invalid.ll" 2> "$output_directory/invalid.err"
invalid=$?
set -e
[[ $status -eq 42 && $invalid -ne 0 ]] || exit 1
err=$output_directory/invalid.err
# The constructor, function (a variable, a nominal int, a literal too large,
# a negative literal) and method arguments; the literal that fits is not
# reported.
[[ $(grep -c 'integer.narrowing:' "$err") -eq 6 ]] || { cat "$err" >&2; exit 1; }
grep -q 'integer.narrowing:Pixel@[0-9]*:u8:i64' "$err"
grep -q 'integer.narrowing:take@[0-9]*:u8:i64' "$err"
grep -q 'integer.narrowing:Counter.add@[0-9]*:u16:i64' "$err"
grep -q '^help: .*u8(value)' "$err"
! grep -q 'E_LLVM\|E_IR' "$err"

# Omitted positional defaults used to silently truncate 256 to 0 and -1
# to 255. Check the declaration even if the caller supplies the value.
cat >"$output_directory/defaults.ab" <<'EOF'
val number: int = 255
fun high(n: u8 = 256): int = int(n)
class Bag {
    fun low(n: u8 = -1): int = int(n)
}
fun Bag.read(n: u8 = number): int = int(n)
fun fits(n: u8 = 255): int = int(n)
fun main: int = high() + Bag().low() + Bag().read(1) + fits()
EOF
err=$output_directory/defaults.err
if "$compiler" --emit-llvm "$output_directory/defaults.ab" > /dev/null 2>"$err"; then
    echo "accepted an implicitly narrowing parameter default" >&2
    exit 1
fi
[[ $(grep -c '^error\[' "$err") -eq 3 ]] || { cat "$err" >&2; exit 1; }
for pair in high:256 Bag.low:-1 read:number; do
    offset=$(LC_ALL=C grep -bo "= ${pair#*:}" "$output_directory/defaults.ab" | cut -d: -f1)
    start=$((offset + 2))
    grep -Fq "integer.narrowing:${pair%:*}@$start:u8:i64" "$err"
    grep -Fq "defaults.ab:$start:$((start + 1))" "$err"
done

# Passing a fitting literal by name, or filling it from a default, must
# give the same value as a positional argument, including at compile time.
named=$project_root/tests/cases/integer-narrowing/named.ab
ABLA_COMPILE_EVAL=interp "$compiler" build "$named" --fast --no-cache -o "$output_directory/named"
[[ $("$output_directory/named") == "0 0" ]]
if command -v wasmtime >/dev/null; then
    "$compiler" build "$named" --target wasm32-wasi --no-cache -o "$output_directory/named.wasm"
    [[ $(wasmtime "$output_directory/named.wasm") == "0 0" ]]
fi

# A class's literal default must fit even when no call inserts it.
cat >"$output_directory/classes.ab" <<'EOF'
class Unused(val n: u8 = 256)
class Negative(val n: u8 = -1)
class Signed(val n: i8 = 128)
class Good(val n: u8 = 255, val m: i8 = -128)
class Converted(val n: u8 = u8(256))
class Overridden(val n: u8 = 257)
fun main: int = int(Overridden(1).n)
EOF
err=$output_directory/classes.err
if "$compiler" --emit-llvm "$output_directory/classes.ab" >/dev/null 2>"$err"; then
    echo "accepted an out-of-range class default" >&2
    exit 1
fi
[[ $(grep -c '^error\[' "$err") -eq 4 ]] || { cat "$err" >&2; exit 1; }
for name in Unused Negative Signed Overridden; do
    grep -Fq "integer.narrowing:$name@" "$err"
done

# An invalid inserted default's offset belongs to the declaring file.
cat >"$output_directory/dep.ab" <<'EOF'
class ByteBox(val n: u8 = 256, val b: bool = true)
fun readByte(n: u8 = -1, b: bool = true): int = int(n)
class Reader {
    fun read(n: u8 = 256, b: bool = true): int = int(n)
}
EOF
cat >"$output_directory/caller.ab" <<'EOF'
import "dep.ab"
// Offsets in dep.ab should never point here.
fun main: int {
    val value: int = 255
    val a = ByteBox(b = true)
    val b = readByte(b = true)
    val c = Reader().read(b = true)
    val d = ByteBox(n = -1)
    val e = readByte(n = value)
    Reader().read(n = 256)
}
EOF
err=$output_directory/caller.err
if "$compiler" --emit-llvm "$output_directory/caller.ab" >/dev/null 2>"$err"; then
    echo "accepted an implicitly narrowing named argument" >&2
    exit 1
fi
[[ $(grep -c 'integer.narrowing:' "$err") -eq 9 ]] || { cat "$err" >&2; exit 1; }
grep -Fq 'dep.ab:26:27' "$err"
for call in 'ByteBox(b = true)' 'readByte(b = true)' 'Reader().read(b = true)'; do
    start=$(LC_ALL=C grep -boF "$call" "$output_directory/caller.ab" | cut -d: -f1)
    grep -Fq "caller.ab:$start:$((start + ${#call}))" "$err"
done
# The spelling matches the normalizer's first temporary for the call at
# byte 93. This is a user local, with no compiler literal marker.
cat >"$output_directory/forged.ab" <<'EOF'
class Box<T> { fun get(n: T): T = n }
fun forged(): u8 {
    val __abla_named_93_1 = 255
    Box<u8>().get(__abla_named_93_1)
}
fun controls(): int {
    val value: int = 255
    val wide = Box<int>().get(n = 256)
    val narrow = Box<u8>().get(n = 256)
    val variable = Box<u8>().get(n = value)
    wide + int(narrow) + int(variable)
}
fun main: int = int(forged())
// Force receiver selection before narrowing the two invalid arguments.
class Bag { fun get(n: u8, b: bool = true): u8 = n }
EOF
[[ $(LC_ALL=C grep -boF 'Box<u8>().get(__abla_named_' "$output_directory/forged.ab" | cut -d: -f1) == 93 ]]
err=$output_directory/forged.err
if "$compiler" --emit-llvm "$output_directory/forged.ab" >/dev/null 2>"$err"; then
    echo "treated a user local as a named literal" >&2
    exit 1
fi
grep -Fq 'integer.narrowing:Box<u8>.get@107:u8:i64' "$err" || { cat "$err" >&2; exit 1; }
[[ $(grep -Fc 'integer.narrowing:Box<u8>.get@' "$err") -eq 3 ]] || { cat "$err" >&2; exit 1; }
echo "integer narrowing: implicit at a call only for literals that fit"
