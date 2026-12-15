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
echo "integer narrowing: implicit at a call only for literals that fit"
