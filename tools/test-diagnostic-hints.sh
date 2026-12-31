#!/usr/bin/env bash
# One mistake, one error, with the fix named: an unknown method is
# method.unknown (with the import that declares it), `?.` on a value that is
# never null and Kotlin's `?:` get one error each, and a defer body may end in
# an assignment. A `{ ... }` statement whose value is dropped is an error (#824); a
# lambda that is a block's value is not.
set -euo pipefail

compiler=${1:-build/ablac.bin}
# The project cases run from their own directory, so a relative compiler path is made absolute here.
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/diagnostic-hints"
mkdir -p "$output_directory"
cases="$project_root/tests/cases/modules"

check() { # file count expected… (count = number of `error[` lines)
    local file=$1 count=$2 status errors; shift 2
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

check invalid-method-unknown 1 "method.unknown:string.fooBar"
check invalid-declaration-trailing 1 "E_PARSE_STATEMENT_SEPARATOR"
check invalid-type-stray-paren 1 "E_PARSE_TOP_LEVEL_DECLARATION" "source[parser]:"
check invalid-import-comment-path 1 "E_IMPORT_PATH_UNQUOTED" "source[import]:"
check invalid-compiler-builtin-arity 2 "E_EVAL_INTRINSIC_ARITY" "compilerGeneratedLiftedFunction expects 8 arguments, got 7" "source[evaluator]:"
check invalid-finalizer-parser-call 2 "E_EVAL_PARSER_CURSOR" "parserExpect needs the cursor of a running subparser" "source[evaluator]:"
check invalid-compile-function-value 1 "E_COMPILE_RESULT_NOT_LIFTABLE" "is a compile function" "source[site]:"
check invalid-array-query-missing-import 1 "method.unknown:array:i64.filter" 'help: `filter` is declared in abla/array/query; add `import "abla/array/query"`'
check invalid-method-missing-import 1 "method.unknown:string.trim" 'help: `trim` is declared in abla/text; add `import "abla/text"`'
check invalid-method-unknown-template 1 "method.unknown:C.fooBar"
check invalid-safe-call 1 "safe-call.non-null:M"
check invalid-unknown-in-arithmetic 1 "identifier:x"
check invalid-elvis-template 1 "E_PARSE_ELVIS" "Abla writes Kotlin's \`?:\` as \`??\`"
check invalid-expected-closing-brace 1 "E_PARSE_EXPECTED_TOKEN" "help: close the construct"
check invalid-parse-stops-paren 1 "E_PARSE_EXPRESSION" 'The `+` operator needs a value on its right.'
check invalid-statement-separator 1 "E_PARSE_STATEMENT_SEPARATOR" "help: Put the next statement on a new line"
check invalid-top-level-statement 1 "E_PARSE_TOP_LEVEL_DECLARATION" "help: Put executable statements inside"
# A `{ ... }` statement whose value is dropped never runs (#824): one error each, with the fix named.
check invalid-discarded-lambda 6 "E_PARSE_DISCARDED_LAMBDA" 'help: to run the statements here, write `if (true) { ... }`'
check invalid-cast-type 1 "E_PARSE_CAST_TYPE"
check invalid-loop-label 1 "E_PARSE_LOOP_LABEL"
check invalid-private-target 1 "E_PARSE_PRIVATE_TARGET"
# A global val or var with no value is one parse error each; it was three errors of the back end with no position.
check invalid-global-without-value 3 "E_PARSE_MISSING_INITIALIZER" "write \`val first = value\`"
# A top-level function or compile fun with no body is one parse error each, at its declaration (an exported one failed in IR
# emission with no place); an interface's member, a method and an extern declaration are not reported.
check invalid-function-without-body 3 "E_PARSE_MISSING_BODY" "the function \`trigger\` has no body" "the function \`unused\` has no body" \
    "the function \`folded\` has no body" "help: write \`= value\` or \`{ ... }\`"
[[ $(grep -A1 "^error\\[E_PARSE_MISSING_BODY\\]" <<<"$diagnostics" | grep -c "^source\\[parser\\]:") -eq 3 ]] ||
    { echo "invalid-function-without-body: an error with no place"; echo "$diagnostics"; exit 1; }
# A declaration with no name, or a name that is not one, has that error and no hint about its value (it echoed half a UTF-8 character).
check invalid-global-without-name 3 "E_PARSE_EXPECTED_TOKEN"
[[ $diagnostics != *E_PARSE_MISSING_INITIALIZER* ]] || { echo "invalid-global-without-name: a hint about a value for a declaration with no name"; echo "$diagnostics"; exit 1; }
# A class named where a value goes was accepted and failed in the typed IR with no place (E_IR_FUNCTION_VERIFICATION, E_IR_EMISSION).
check invalid-class-as-value 5 "class.as-value:A" "a class is not a value"
check invalid-class-default-cycle 38 "constructor.arity:P" "E_NAMED_ARGUMENT_DEFAULT_CYCLE" "inside an \`if\` or \`when\` branch too" 'builds a `P` again'
# A function's or method's default that calls it again by name was expanded until the stack ran out.
check invalid-function-default-cycle 4 "E_NAMED_ARGUMENT_DEFAULT_CYCLE" 'calls `direct` again' 'calls `first` again' 'calls `grow` again' "calls the function again"
# Two classes of one name: the cycle is not reported there, and the region check followed the default until the stack ran out.
check invalid-class-default-duplicate 1 "symbol.duplicate:K"
# An import with a mistake in it is an import provider expression that does not parse: the error names the import (it had no place).
check invalid-import-provider 1 "E_IMPORT_PROVIDER_PARSE" "source[import]:"
# A subparser that fails is counted once, as what it reported: 60 `<` in a $jsonw literal were 17 errors, one with a text and 16 padding lines.
check invalid-jsonw-long-key 1 "E_SUBPARSER_FAILURE" "expected \`:\` after a \$json object key"
# A refused compiler API call and a bad compiler.transform handler name the transform that asked: they had no place.
check invalid-transform-positions 5 "E_COMPILER_TRANSFORM_EXTENSION_FIELD" "E_COMPILER_TRANSFORM_HANDLER"
[[ $(grep -A1 "^error\\[E_COMPILER_TRANSFORM_" <<<"$diagnostics" | grep -c "^source\\[eval\\]:") -eq 3 && $(grep -A1 "^error\\[E_SEMANTIC\\]" <<<"$diagnostics" | grep -c "^source\\[semantic\\]:") -eq 2 ]] ||
    { echo "invalid-transform-positions: an error without a place"; echo "$diagnostics"; exit 1; }
# A compile-time operation the build did not authorize names the call that asked.
check invalid-native-denied 1 "E_COMPILE_NATIVE_DENIED" "needs the \`transform.library\` compile capability"
[[ $(grep -A1 "^error\\[E_COMPILE_NATIVE_DENIED" <<<"$diagnostics" | grep -c "^source\\[eval\\]:") -eq 1 ]] ||
    { echo "invalid-native-denied: an error without a place"; echo "$diagnostics"; exit 1; }

# A #compilerGrant the build did not authorize, and one that names no capability, say where they are.
check invalid-grant-positions 2 \
    'error[E_SEMANTIC]: This project has not authorized `trusted.native` at compile time.' \
    'detail: compile.capability-not-authorized:trusted.native' \
    'error[E_SEMANTIC]: The compiler does not recognize `no.such.capability` as a capability.' \
    'detail: compile.capability-unknown:no.such.capability'
[[ $(grep -A1 '^error\[E_SEMANTIC\]:' <<<"$diagnostics" | grep -c '^source\[semantic\]:') -eq 2 ]] ||
    { echo "invalid-grant-positions: an error without a place"; echo "$diagnostics"; exit 1; }

# A grant in an imported file names that file (it named the entry file and an offset of the other).
grant_output=$("$compiler" build "$cases/../grant-positions/main.ab" -o "$output_directory/grant-positions" 2>&1) && { echo "grant-positions: built"; exit 1; }
[[ $grant_output == *"source[semantic]:"*"grant-positions/lib.ab:"* && $grant_output == *"--> "*"grant-positions/lib.ab:"* && $grant_output != *"grant-positions/main.ab:"*"compile.capability"* ]] ||
    { echo "grant-positions: wrong place"; echo "$grant_output"; exit 1; }
# Two files with a grant at the same offset: each error names its own file.
same_output=$("$compiler" build "$cases/../grant-positions-same/main.ab" -o "$output_directory/grant-positions-same" 2>&1) && { echo "grant-positions-same: built"; exit 1; }
[[ $same_output == *"--> "*"grant-positions-same/lib.ab:3:2"* && $same_output == *"--> "*"grant-positions-same/main.ab:3:2"* ]] ||
    { echo "grant-positions-same: wrong place"; echo "$same_output"; exit 1; }

# A typed query that fails before its expression resolved names the call.
# Both reported finalizer errors count, without an unclassified third.
# The failed strlen initializer already explains why length has no type.
check invalid-typed-query-position 4 "E_EXT_TYPED_QUERY_BEFORE_RESOLUTION" "E_EVAL_EXPRESSION" \
    "call.target:strlen" "call.target:generatedConversionMetadata" \
    "0 parser, 2 extension, 2 semantic, 0 IR, 4 total error"
[[ $diagnostics != *E_COMPILER_UNCLASSIFIED* ]] || { echo "$diagnostics"; exit 1; }
[[ $(grep -A1 "^error\\[E_EXT_TYPED_QUERY_BEFORE_RESOLUTION" <<<"$diagnostics" | grep -c "^source\\[eval\\]:") -eq 1 ]] ||
    { echo "invalid-typed-query-position: an error without a place"; echo "$diagnostics"; exit 1; }
# A handler's typed query on a call of an unknown function: the one error names the function, at the call.
check invalid-typed-query-unknown-call 1 "No function or class called \`incrementCounter\` is visible here." \
    "invalid-typed-query-unknown-call.ab:29:21" "context[generated-extension-finalizer]: \`finish\`" \
    "0 parser, 1 extension, 0 semantic, 0 IR, 1 total error"
# The errors of actions in a file that only has actions are in that file (they were put in the file that declares).
action_output=$("$compiler" build "$cases/../action-positions/main.ab" -o "$output_directory/action-positions" 2>&1) && { echo "action-positions: built"; exit 1; }
[[ $(grep -c "^  --> .*action-positions/helper.ab:[78]:" <<<"$action_output") -eq 4 && $action_output != *"--> "*"action-positions/main.ab"* ]] ||
    { echo "action-positions: wrong place"; echo "$action_output"; exit 1; }

# A semantic error naming a very long text is cut, and keeps its place.
check invalid-long-name 1 "detail: identifier:qqq"
[[ $(grep "^error\\[E_SEMANTIC\\]" <<<"$diagnostics" | awk '{ print length($0) }') -lt 400 && $diagnostics == *"--> "*"invalid-long-name.ab:2:"* ]] ||
    { echo "invalid-long-name: not cut or no place"; echo "$diagnostics" | cut -c1-300; exit 1; }

# What an import provider's expression reports when it runs is at the import (its own offsets said `at 1:2` and no place).
check invalid-import-provider-eval 4 "E_EVAL_EXPRESSION" "E_IMPORT_PROVIDER_RESULT"
[[ $(grep -A1 "^error\\[" <<<"$diagnostics" | grep -c "^source\\[import\\]:") -eq 4 ]] ||
    { echo "invalid-import-provider-eval: an error without a place"; echo "$diagnostics"; exit 1; }
# The same through a project (build --project goes through the import discovery) and with the import in a second module: each error is at b.ab.
project_output=$(cd "$cases/../import-provider-project" && "$compiler" build --project . -o "$output_directory/import-provider-project" 2>&1) && { echo "import-provider-project: built"; exit 1; }
[[ $(grep -A1 "^error\\[" <<<"$project_output" | grep -c "^source\\[import\\]:.*src/b.ab:") -ge 4 && $(grep -c "^  --> .*src/b.ab:3:1$" <<<"$project_output") -ge 4 &&
    $project_output != *"source[import]:"*"src/main.ab"* ]] ||
    { echo "import-provider-project: wrong place"; echo "$project_output"; exit 1; }
# package update goes through the same discovery, and stops at the provider before it fetches anything.
update_output=$(cd "$cases/../import-provider-project" && "$compiler" package update --project . 2>&1) && { echo "import-provider-project: update succeeded"; exit 1; }
[[ $(grep -c "^  --> .*src/b.ab:3:1$" <<<"$update_output") -ge 1 ]] ||
    { echo "import-provider-project: update has no place"; echo "$update_output"; exit 1; }

"$compiler" build "$cases/defer-assignment-tail.ab" -o "$output_directory/defer-assignment-tail" >/dev/null
actual=$("$output_directory/defer-assignment-tail")
[[ $actual == "1 x 2 3" ]] || { echo "defer-assignment-tail: '$actual'"; exit 1; }
"$compiler" build "$cases/trailing-lambda-member-call.ab" -o "$output_directory/trailing-lambda-member-call" >/dev/null
actual=$("$output_directory/trailing-lambda-member-call")
[[ $actual == "30 11 101 0" ]] || { echo "trailing-lambda-member-call: '$actual'"; exit 1; }
"$compiler" build "$cases/lambda-block-values.ab" -o "$output_directory/lambda-block-values" >/dev/null
actual=$("$output_directory/lambda-block-values")
[[ $actual == "21 second inner 1" ]] || { echo "lambda-block-values: '$actual'"; exit 1; }
node "$project_root/tests/analysis-graph/cascades.mjs" "$compiler" "$output_directory"
echo "diagnostic hints: method.unknown (+ import), ?. and ?:, defer ending in an assignment, trailing lambda after a member call, a dropped { ... } statement"
node "$project_root/tests/analysis-graph/failed-operands.mjs" "$compiler" "$output_directory"
node "$project_root/tests/analysis-graph/newcomer.mjs" "$compiler" "$output_directory"
node "$project_root/tests/analysis-graph/invalid-utf8.mjs" "$compiler" "$output_directory"
node "$project_root/tests/analysis-graph/refactoring.mjs" "$compiler" "$output_directory"
