#!/usr/bin/env bash
# A `#` site's effects are read from its expression as inferred (SHARED-TREE-CHANGE): a lambda's untyped parameter has
# its expected type by then, so a call of that parameter is not a call of a top-level function of the same name.
# tests/cases/compile-effect-binding, none of which is granted `environment`:
#   - untyped-parameter: `{ env -> env("a") }` calls its parameter only: built and run, it prints "aa" (it was refused
#     with compile.effect-denied:environment, the walk having read the parameter before it had a type);
#   - typed-parameter: the same with the type written: built as before;
#   - calls-top-level: a lambda that calls the top-level `env` is refused, as before;
#   - other-arity: a call of the parameter's name with another number of arguments is a call of the top-level `env`,
#     and is refused: the walk counts a top-level function whenever a binding's type isn't a function of that arity;
#   - null-default: a method called on `x ?? y` is the operands' own, not every method of that name in the program;
#   - null-default-raw: the same where the operands' own method reads raw memory is refused for trusted.native.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cases=$project_root/tests/cases/compile-effect-binding
mkdir -p "$project_root/build"
out=$(mktemp -d "$project_root/build/compile-effect-binding.XXXXXX")
trap 'rm -rf -- "$out"' EXIT
fail() { printf 'compile effect binding: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }

built() {
    local name=$1 expected=$2 status=0
    timeout 120 "$compiler" run --cache-dir "$out/cache-$name" "$cases/$name.ab" > "$out/$name.log" 2>&1 || status=$?
    [[ $status == 0 ]] || fail "$name: refused (status $status)" "$out/$name.log"
    grep -qx "$expected" "$out/$name.log" || fail "$name: does not print $expected" "$out/$name.log"
}
refused() {
    local name=$1 capability=${2:-environment} status=0
    timeout 120 "$compiler" run --cache-dir "$out/cache-$name" "$cases/$name.ab" > "$out/$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "$name: built and ran" "$out/$name.log"
    grep -q "compile.effect-denied:$capability:" "$out/$name.log" || fail "$name: not refused for $capability" "$out/$name.log"
}

built untyped-parameter aa
built typed-parameter aa
refused calls-top-level
refused other-arity
built null-default dabc
refused null-default-raw trusted.native
echo "compile effect binding: a lambda's untyped parameter is called as its inferred type; a top-level function it may reach is still counted"

# Recovery reads the repeated fragments as parameters. Typing the extension request
# binds them all together. Rebuilding each name's bindings per occurrence exhausted 2 GiB.
# (The subparser is in a module of its own: one in a file that doesn't parse isn't run.)
cat > "$out/capture.ab" <<'SOURCE'
import "abla/compiler"
import "abla/compiler/parser"
compile fun finalizeImmutableCapture(payload: string, expression: SyntaxExpression): GeneratedModuleBuilder {
    val none: array<GeneratedModuleBuilder> = []
    none[0]
}
compile fun parseImmutableCapture(cursor: ParserCursor): SyntaxExpression {
    val expression = parserParseAblaExpression(cursor)
    compilerRecordGeneratedExtensionRequest(
        "reactive.invalid.immutable",
        "invalidImmutable",
        expression,
        finalizeImmutableCapture
    )
    expression
}
#compilerRegisterSubparser("immutableCapture", parseImmutableCapture)
SOURCE
{
    printf 'import "./capture.ab"\nfun inspect(var state'
    for ((i=0; i<2048; i++)); do printf '{ x -> '; done
    printf '%s\n' ': MutableLiftState): void {' '    $immutableCapture(mutateLiftState(state))'
} >"$out/recovery.ab"
status=0
ABLA_MAX_MEMORY_MB=2048 ABLA_MAX_SECONDS=30 "$project_root/tools/run-limited.sh" \
    "$compiler" --emit-llvm "$out/recovery.ab" >"$out/recovery.log" 2>&1 || status=$?
[[ $status == 1 ]] || fail "recovery: expected a diagnostic (status $status)" "$out/recovery.log"
grep -q 'E_PARSE_PARAMETER_SEPARATOR' "$out/recovery.log" || fail "recovery: missing parameter error" "$out/recovery.log"
grep -q 'context\[generated-extension-finalizer\]' "$out/recovery.log" || fail "recovery: missed finalizer" "$out/recovery.log"
