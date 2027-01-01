#!/usr/bin/env bash
# `?.` and `??`: the program checks chains, skipped arguments, lazy defaults,
# grouping, `?? return`/`break`/`continue` and the same under `#`; each
# fixture is one mistake with one error naming it.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/null-operators"
mkdir -p "$output_directory"
cases="$project_root/tests/cases/modules"

"$compiler" build "$cases/null-operators.ab" -o "$output_directory/program"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/program"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "null operators: program expected 42, got $status" >&2
    exit 1
fi

# The type of a `??` chain and what each scope narrows (null-default-types.ab): its output, line by line.
"$compiler" build "$cases/null-default-types.ab" -o "$output_directory/types"
expected=$'2 4 3\nc end a\n4 -1 3\n2 30 37\n16 9 106 6\n3 7 -1 34 504\n16 -2 1 9 6\n2 3 -5\n4 5 1 3 0'
actual=$("$project_root/tools/run-limited.sh" "$output_directory/types")
if [[ $actual != "$expected" ]]; then
    echo "null operators: null-default-types printed" >&2
    echo "$actual" >&2
    exit 1
fi

# A `when` whose first arm is `null` is nullable (when-null-arm.ab), as one whose `null` comes later is.
"$compiler" build "$cases/when-null-arm.ab" -o "$output_directory/when-null-arm"
set +e
actual=$("$project_root/tools/run-limited.sh" "$output_directory/when-null-arm")
status=$?
set -e
if [[ $status -ne 42 || $actual != "true 4 true 1 4 true 3 zero true many true" ]]; then
    echo "null operators: when-null-arm expected 42 and its line, got $status" >&2
    echo "$actual" >&2
    exit 1
fi

check() { # file count expected… (count = number of `error[` lines)
    local file=$1 count=$2 status errors diagnostics; shift 2
    set +e
    diagnostics=$("$compiler" build "$cases/$file.ab" -o "$output_directory/$file" 2>&1)
    status=$?
    set -e
    [[ $status -ne 0 ]] || { echo "$file: built"; exit 1; }
    errors=$(grep -c '^error\[' <<<"$diagnostics" || true)
    [[ $errors -eq $count ]] || { echo "$file: $errors errors, expected $count"; echo "$diagnostics"; exit 1; }
    for text in "$@"; do
        [[ $diagnostics == *"$text"* ]] || { echo "$file: missing '$text'"; echo "$diagnostics"; exit 1; }
    done
}

check invalid-safe-call 1 "safe-call.non-null:M" "Use \`.\`"
check invalid-null-default-non-null 1 "null-default.non-null:i64"
check invalid-null-default-type 1 "null-default.type:string:i64"
check invalid-safe-call-assignment 1 "E_PARSE_ASSIGNMENT_TARGET" "a \`?.\` chain is not assignable"
check invalid-null-default-resource 1 "ownership.move-required" "\`move(a) ?? b\`"
check invalid-elvis-template 1 "E_PARSE_ELVIS" "as \`??\`"

# A call that changes its receiver through `?.` is refused where the plain call is, with the same error (@ is the access).
refused() { # name code declarations body
    local name=$1 code=$2 form access nullable diagnostics
    for form in plain safe; do
        if [[ $form == plain ]]; then access=. nullable=; else access='?.' nullable='?'; fi
        {
            echo 'class C(var n: int) { fun add(d: int): void { this.n += d; return } }'
            printf '%s\nfun main {\n%s\n}\n' "$3" "$4"
        } | sed "s/@/$access/g; s/_N/$nullable/g" > "$output_directory/$name-$form.ab"
        if diagnostics=$("$compiler" build "$output_directory/$name-$form.ab" -o "$output_directory/$name-$form" 2>&1); then
            echo "$name-$form: built"; exit 1
        fi
        [[ $(grep -c '^error\[' <<<"$diagnostics") == 1 && $diagnostics == *"detail: $code"* && $diagnostics != *"local alias"* ]] ||
            { echo "$name-$form: expected one $code"; echo "$diagnostics"; exit 1; }
    done
}

refused parameter ownership.mutable-borrow:receiver.C.add 'fun f(a: array<C_N>): void { a[0]@add(1); return }' 'f([C(1)])'
refused parameter-field ownership.mutable-borrow:receiver.C.add 'class H(val one: C_N)
fun f(h: H): void { h.one@add(1); return }' 'f(H(C(1)))'
refused parameter-rows ownership.borrow-mutation:append:a 'fun f(a: array<array<int>_N>): void { a[0]@append(1); return }' 'f([[1]])'
refused method ownership.mutable-borrow:receiver.H.go 'class H(var one: C_N) { fun go(): void { this.one@add(1); return } }
fun f(h: H): void { h.go(); return }' 'f(H(C(1)))'
refused method-bare ownership.mutable-borrow:receiver.H.go 'class H(var one: C_N) { fun go(): void { one@add(1); return } }
fun f(h: H): void { h.go(); return }' 'f(H(C(1)))'
refused shared ownership.borrow-mutation:append 'resource class R(val rows: array<array<int>_N>) { fun drop(): void { return } }' \
    'val s = Shared(R([[1]]))
s.get().rows[0]@append(1)'

echo "null operators: ?. chains, ?? defaults, precedence, leaving defaults, # parity, diagnostics"
