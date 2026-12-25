#!/usr/bin/env bash
# Errors whose help once sent the writer the wrong way, each with the help
# that names the cause (tests/misdirected-diagnostics):
#   - a call of a function declared in a file beside this one that nothing imports names that file and its import (a
#     private one there is not offered);
#   - a misspelling one edit from two names (`printl`) offers both;
#   - calling a nullable function value (a local, or a field) says it may be null and how to call it;
#   - a closure that changes what it captured, passed for a plain function type, shows both types as written
#     (`() -> int`, `FnMut() -> int`), not the reason code cut at its `:`;
#   - a body that can end without a `return` (after an `if` with no `else`, after a loop) says so, not that a value is
#     `void`.
#   tools/test-misdirected-diagnostics.sh [compiler]
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output="$project_root/build/misdirected-diagnostics"
rm -rf -- "$output"
mkdir -p "$output"
cp -R -- "$project_root"/tests/misdirected-diagnostics/. "$output/"

check() { # file count expected… [!unexpected…] (count = number of `error[` lines)
    local file=$1 count=$2 status errors text; shift 2
    set +e
    diagnostics=$(cd "$output" && "$compiler" build "$file" -o "$output/${file//\//-}.out" 2>&1)
    status=$?
    set -e
    [[ $status -ne 0 ]] || { echo "$file: built"; exit 1; }
    errors=$(grep -c '^error\[' <<<"$diagnostics" || true)
    [[ $errors -eq $count ]] || { echo "$file: $errors errors, expected $count"; echo "$diagnostics"; exit 1; }
    for text in "$@"; do
        if [[ $text == '!'* ]]; then
            [[ $diagnostics != *"${text:1}"* ]] || { echo "$file: unexpected '${text:1}'"; echo "$diagnostics"; exit 1; }
        else
            [[ $diagnostics == *"$text"* ]] || { echo "$file: missing '$text'"; echo "$diagnostics"; exit 1; }
        fi
    done
}

check beside/main.ab 2 "call.target:orgMine" \
    'help: `orgMine` is declared in org_rules.ab, beside this file, which no module of the program imports; add `import "./org_rules.ab"`' \
    "call.target:hiddenRule" '!`hiddenRule` is declared in'
check tied.ab 1 "call.target:printl" 'Did you mean `print` or `println`?'
check nullable-local.ab 1 "call.target:g" '`g` may be null and cannot be called without a check.' \
    'help: `g` has type `(() -> int)?`, so it may be null: call it after a check, `if (g != null) g(...)`, or read it first, `val call = g ?? return`'
check nullable-field.ab 1 "method.unknown:Box.action" 'The field `Box.action` may be null and cannot be called without a check.' \
    'help: `Box.action` is a field of type `(() -> int)?`, not a method, and it may be null: read it first, `val call = <value>.action ?? return`, then `call(...)`'
check closure-family.ab 1 "function.argument:twice" \
    'The first argument to `twice` must be `() -> int`, but this value is `FnMut() -> int`.' \
    'declare the parameter `var g: FnMut() -> int`' '!takes `function` there'
check missing-return-if.ab 1 "function.result:sign" \
    'help: not every path through `sign` returns a value: when its last `if` isn'"'"'t taken, the body ends with no `int`; add a `return` after the `if`, or an `else`' \
    '!this value is `void`'
check missing-return-loop.ab 1 "function.result:firstEven" \
    'help: not every path through `firstEven` returns a value: after its last loop the body ends with no `int`; add a `return` after the loop' \
    '!this value is `void`'
echo "misdirected diagnostics: a function in an unimported file beside, a tied misspelling, nullable function calls, a closure's types, a body that can end without a return"

check routes.ab 1 'ownership.mutable-borrow:receiver.HttpRouter.post' \
    'register routes on a local router' 'router.get(…)' 'router.post(…)'
check missing-return-binding.ab 1 'function.result:label:string:void' \
    'missing-return-binding.ab:2:5' 'final binding gives no result' 'expression of type `string`'
check missing-return-var.ab 1 'function.result:result:i64:void' \
    'missing-return-var.ab:2:5' 'expression of type `int`'
check wasm-call.ab 1 'native.trust:showCount' 'trusted("reason")' 'your promise' 'checking the host function'
check plain-extern.ab 1 'native.trust:external' '!your promise'
check outside/main.ab 1 'native.trust:showCount' '!your promise'
check forgot/main.ab 2 'call.target:Ticket' 'call.target:code' 'add `import "./model.ab"`'
[[ $(grep -cF 'add `import "./model.ab"`' <<<"$diagnostics") == 1 ]] || { echo "$diagnostics"; exit 1; }
echo 'misdirected diagnostics: route chains, final bindings, own Wasm imports and repeated sibling imports'
