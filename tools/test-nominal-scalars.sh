#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
output_directory=$project_root/build/tests/nominal-scalars
mkdir -p "$output_directory"

"$compiler" build \
    "$project_root/tests/cases/modules/nominal-scalar.ab" \
    -o "$output_directory/nominal-scalar"
set +e
"$output_directory/nominal-scalar"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    printf 'nominal scalar fixture returned %d, expected 42\n' "$status" >&2
    exit 1
fi

"$compiler" build \
    "$project_root/tests/cases/modules/inferred-nominal-global-method.ab" \
    -o "$output_directory/inferred-nominal-global-method"
set +e
"$output_directory/inferred-nominal-global-method"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    printf 'inferred nominal global fixture returned %d, expected 42\n' \
        "$status" >&2
    exit 1
fi

"$compiler" build \
    "$project_root/tests/cases/modules/nominal-global-extension-name.ab" \
    -o "$output_directory/nominal-global-extension-name"
set +e
"$output_directory/nominal-global-extension-name"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    printf 'same-name global/extension fixture returned %d, expected 42\n' \
        "$status" >&2
    exit 1
fi

"$compiler" build \
    "$project_root/tests/cases/modules/module-val-constant.ab" \
    -o "$output_directory/module-val-constant"
set +e
"$output_directory/module-val-constant"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    printf 'module val constant fixture returned %d, expected 42\n' \
        "$status" >&2
    exit 1
fi

"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/module-val-constant.ab" \
    >"$output_directory/module-val-constant.ll"
grep -Eq '= internal constant i64 42(,|$)' \
    "$output_directory/module-val-constant.ll"
grep -Eq '= internal constant i64 128(,|$)' \
    "$output_directory/module-val-constant.ll"
grep -Eq '= internal global i64 0(,|$)' \
    "$output_directory/module-val-constant.ll"

"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/native-narrow-scalar.ab" \
    >"$output_directory/native-narrow-scalar.ll"
grep -Fq 'call i32 @narrowSignedStatus()' \
    "$output_directory/native-narrow-scalar.ll"
grep -Fq 'sext i32 %native.result to i64' \
    "$output_directory/native-narrow-scalar.ll"
grep -Fq 'call i8 @narrowUnsignedValue()' \
    "$output_directory/native-narrow-scalar.ll"
grep -Fq 'zext i8 %native.result' \
    "$output_directory/native-narrow-scalar.ll"
if grep -Fq 'call void @abla_equal' \
    "$output_directory/native-narrow-scalar.ll"; then
    echo 'native narrow scalar comparison used boxed equality' >&2
    exit 1
fi

if "$compiler" build \
    "$project_root/tests/cases/modules/invalid-nominal-scalar-conversion.ab" \
    -o "$output_directory/invalid" \
    >"$output_directory/invalid.out" 2>"$output_directory/invalid.err"; then
    echo 'implicit underlying-to-nominal conversion unexpectedly compiled' >&2
    exit 1
fi
grep -Fq 'function.argument:usePin' "$output_directory/invalid.err"

"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/nominal-scalar.ab" \
    >"$output_directory/nominal-scalar.ll"
if grep -Eq '%(Pin|Nominal)' "$output_directory/nominal-scalar.ll"; then
    echo 'nominal scalar leaked a wrapper type into LLVM IR' >&2
    exit 1
fi
grep -Eq '^@nominal_pin_round_trip = alias i64 \(i64\), ptr @abla_fn_.*_direct$' \
    "$output_directory/nominal-scalar.ll"
if grep -Eq 'define void @nominal_pin_round_trip\(ptr sret' \
    "$output_directory/nominal-scalar.ll"; then
    echo 'nominal scalar crossed a boxed function ABI' >&2
    exit 1
fi
opt -passes=default\<O2\> -S \
    "$output_directory/nominal-scalar.ll" \
    -o "$output_directory/nominal-scalar-optimized.ll"
awk '
    /define .*@nominal_pin_choose\(/ { inside = 1 }
    inside { print }
    inside && /^}/ { exit }
' "$output_directory/nominal-scalar-optimized.ll" \
    >"$output_directory/nominal-pin-choose.ll"
grep -Fq 'select i1' "$output_directory/nominal-pin-choose.ll"
if grep -Fq '%AblaValue' "$output_directory/nominal-pin-choose.ll"; then
    echo 'nominal scalar conditional retained a boxed temporary' >&2
    exit 1
fi

echo 'nominal scalar typing and zero-cost lowering passed'

# A value of the type a nominal type is built on is refused with the way to convert it, wherever a value is given. An enum has no
# such conversion, and another type's value isn't told of one.
cat > "$output_directory/convert.ab" <<'ABLA'
type Id = int
enum Color { Red, Green }
fun f(x: Id): int = 0
fun paint(c: Color): int = 0
fun g(): Id = 3
fun main: int {
    val n = 4
    val a: Id = n
    val d = { x: Id -> 0 }
    d(n + 1)
    paint(n)
    f("text")
    f(7)
}
ABLA
if "$compiler" --emit-llvm "$output_directory/convert.ab" >/dev/null 2>"$output_directory/convert.err"; then
    echo 'nominal scalar: an int was accepted as an Id' >&2; exit 1
fi
for value in 3 n 'n + 1' 7; do
    grep -qF "\`Id\` is a type of its own. Write \`Id($value)\` to convert the value." "$output_directory/convert.err" ||
        { echo "nominal scalar: no conversion of $value" >&2; cat "$output_directory/convert.err" >&2; exit 1; }
done
[[ $(grep -c 'is a type of its own' "$output_directory/convert.err") == 4 && $(grep -c '^error\[' "$output_directory/convert.err") == 6 ]] ||
    { echo 'nominal scalar: the conversion is named somewhere else too' >&2; cat "$output_directory/convert.err" >&2; exit 1; }
