#!/usr/bin/env bash
# Each pair differs at one marker. The corrected twin must still compile.
set -euo pipefail
compiler=${1:-build/ablac.bin}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out=$root/build/beginner-typos
mkdir -p "$out"
check() {
    local name=$1 code=$2 place=$3 hint=$4 bad=$5 good=$6 source=$7
    local line='^help: '
    if [[ $name == if-close || $name == call-wrong ]]; then line='^error\['; fi
    local file=$out/$name.ab log=$out/$name.log
    printf '%s\n' "${source/@/$bad}" >"$file"
    if "$compiler" --emit-llvm "$file" >/dev/null 2>"$log" ||
        [[ $(grep -c '^error\[' "$log") != 1 ]] ||
        ! grep -Fq "error[$code]" "$log" ||
        ! grep -Fxq "  --> $file:$place" "$log" ||
        ! grep "$line" "$log" | grep -F "$hint" >/dev/null; then
        echo "unexpected diagnostic for $name" >&2
        head -20 "$log" >&2
        exit 1
    fi
    printf '%s\n' "${source/@/$good}" >"$file"
    "$compiler" --emit-llvm "$file" >/dev/null
}
check parameter-comma E_PARSE_PARAMETER_SEPARATOR 1:16 'insert `,`' '' ',' \
    $'fun add(a: int@ b: int): int = a + b\nfun main: int = add(1, 2)'
check field-comma E_PARSE_PARAMETER_SEPARATOR 1:23 'insert `,`' '' ',' \
    $'class Pair(val x: int@ val y: int)\nfun main: int = Pair(1, 2).x'
check parameter-close E_PARSE_EXPECTED_TOKEN 1:17 'insert `)`' '' ')' \
    $'fun twice(x: int@: int = x * 2\nfun main: int = twice(3)'
check parameter-colon E_PARSE_PARAMETER_COLON 1:13 'insert `:`' '' ':' \
    $'fun twice(x@ int): int = x * 2\nfun main: int = twice(3)'
check result-colon E_PARSE_RESULT_COLON 1:19 'insert `:`' '' ':' \
    $'fun twice(x: int)@ int = x * 2\nfun main: int = twice(3)'
check bare-value E_PARSE_INITIALIZER 2:11 'insert `=`' '' '=' \
    $'fun main: int {\n    val x@ 42\n    x\n}'
check colon-value E_PARSE_INITIALIZER 2:11 'use `=`' ':' '=' \
    $'fun main: int {\n    val x @ 42\n    x\n}'
check equal-value E_PARSE_INITIALIZER 2:11 'use `=`' '==' '=' \
    $'fun main: int {\n    val x @ 42\n    x\n}'
check compare-condition E_PARSE_CONDITION_ASSIGNMENT 3:11 'use `==`' '=' '==' \
    $'fun main: int {\n    val x = 1\n    if (x @ 1) 3 else 4\n}'

# Check both a cold and a cached build. Turning off import warnings is independent.
cat >"$out/compare.ab" <<'ABLA'
fun main: int {
    var x = 1
    x == 2
    x
}
ABLA
cache=$(mktemp -d "$out/cache.XXXXXXXX")
trap 'rm -rf "$cache"' EXIT
export ABLA_CACHE_DIR="$cache"
for pass in cold warm; do
    "$compiler" build "$out/compare.ab" --fast --no-warn-unused-imports -o "$out/compare" 2>"$out/$pass.log"
    [[ $(grep -c '^warning\[W_DISCARDED_COMPARISON\]' "$out/$pass.log") == 1 ]]
    grep -Fxq "  --> $out/compare.ab:3:5" "$out/$pass.log"
    grep -F 'use `=`' "$out/$pass.log" >/dev/null
done
grep -F 'W_DISCARDED_COMPARISON' "$cache"/native-*.source >/dev/null
sed 's/x == 2/x = 2/' "$out/compare.ab" >"$out/update.ab"
"$compiler" --emit-llvm "$out/update.ab" >/dev/null 2>"$out/update.log"
if grep -F 'W_DISCARDED_COMPARISON' "$out/update.log"; then exit 1; fi

cat >"$out/operands.ab" <<'ABLA'
fun one: int = 1
fun equal(x: int): bool { x == 1 }
fun main: int {
    val x = 1
    one() < x
    x >= 1 + one()
    var y = 0
    x == (y = 2)
    var b = false
    if (b = true) { x != 3 }
    if (equal(x)) 1 else 0
}
ABLA
"$compiler" --emit-llvm "$out/operands.ab" >/dev/null 2>"$out/operands.log"
if grep -F 'W_DISCARDED_COMPARISON' "$out/operands.log"; then exit 1; fi

sed 's/x == 2/x < 2/' "$out/compare.ab" >"$out/less.ab"
"$compiler" --emit-llvm "$out/less.ab" >/dev/null 2>"$out/less.log"
[[ $(grep -c '^warning\[W_DISCARDED_COMPARISON\]' "$out/less.log") == 1 ]]
check missing-fun E_PARSE_TOP_LEVEL_DECLARATION 1:1 'insert `fun`' '' 'fun ' '@main: int = 42'
for word in let const; do
    check "$word" E_PARSE_BINDING_KEYWORD 2:5 'use `val`' "$word" val \
        $'fun main: int {\n    @ x = 42\n    x\n}'
done
for word in function def; do
    check "$word" E_PARSE_TOP_LEVEL_DECLARATION 1:1 'use `fun`' "$word" fun '@ main: int = 42'
done
check generic-result E_PARSE_RESULT_COLON 1:12 'insert `:`' '' ':' \
    $'fun list()@ array<int> = [2]\nfun main: int = list()[0]'
check nullable-result E_PARSE_RESULT_COLON 1:13 'insert `:`' '' ':' \
    $'fun maybe()@ int? = null\nfun main: int = maybe() ?? 0'
cat >"$out/names.ab" <<'ABLA'
fun function(def: int): int {
    val let = def
    val const = let + 1
    const
}
fun main: int = function(41)
ABLA
"$compiler" --emit-llvm "$out/names.ab" >/dev/null

cat >"$out/child.ab" <<'ABLA'
fun main: int {
    val n = 1
    n != 2
    n
}
ABLA
cat >"$out/outer.ab" <<'ABLA'
import "abla/build"
fun before(n: int): int {
    n < 2
    n
}
val built = #buildProgram("child", "child.ab", "child", "host", "executable", true, false)
fun main: int {
    val n = before(1)
    n > 2
    if (built) n else 0
}
ABLA
"$compiler" build "$out/outer.ab" -o "$out/outer" --fast --no-cache 2>"$out/outer.log"
[[ $(grep -c '^warning\[W_DISCARDED_COMPARISON\]' "$out/outer.log") == 3 ]]
for place in outer.ab:3:5 outer.ab:9:5 child.ab:3:5; do
    [[ $(grep -Fc "/$place" "$out/outer.log") == 1 ]]
done
check list-comma E_PARSE_ARRAY_SEPARATOR 2:17 'insert `,`' '' ',' \
    $'fun main: int {\n    val xs = [1@ 2, 3]\n    xs[0]\n}'
add=$'fun add(a: int, b: int): int = a + b\nfun main: int = add'
check call-comma E_PARSE_ARGUMENT_SEPARATOR 2:23 'insert `,`' '' ',' "$add(1@ 2)"
check call-close E_PARSE_EXPECTED_TOKEN 2:20 'close the construct with `)`' '' ')' "$add(1, 2@"
check call-open E_PARSE_EXPECTED_TOKEN 2:21 'insert `(`' ' ' '(' "$add@1, 2)"
check if-close E_PARSE_EXPECTED_TOKEN 1:26 'Close the `if` condition with `)` before the first branch.' '' ')' 'fun main: int = if (true@ 1 else 0'
check group-close E_PARSE_EXPECTED_TOKEN 1:17 'close the construct with `)`' '' ')' 'fun main: int = (2 + 3@ * 4'
check list-close E_PARSE_EXPECTED_TOKEN 2:14 'close the construct with `]`' '' ']' \
    $'fun main: int {\n    val xs = [1, 2@\n    xs[0]\n}'
check index-close E_PARSE_EXPECTED_TOKEN 4:1 'close the construct with `]`' '' ']' \
    $'fun main: int {\n    val xs = [1, 2]\n    xs[0@\n}'
check call-wrong E_PARSE_EXPECTED_TOKEN 2:25 'The argument list ends with `)`, but this is `]`.' ']' ')' "$add(1, 2@"
check body-close E_PARSE_EXPECTED_TOKEN 1:15 'close the construct with `}`' '' '}' $'fun main: int {\n    42\n@'
check else-close E_PARSE_EXPECTED_TOKEN 2:20 'insert `}`' '' '}' \
    $'fun main: int {\n    if (true) { 1 @ else { 0 }\n}'
check body-open E_PARSE_MISSING_BODY 1:15 'insert `{`' '' '{' $'fun main: int @\n    42\n}'
check unclosed-string E_PARSE_STRING_UNTERMINATED 2:20 'closing double quote' '' '"' \
    $'import "abla/io"\nfun main { println("hi@) }'
check empty-string E_PARSE_STRING_UNTERMINATED 2:20 'closing double quote' '' '"' \
    $'import "abla/io"\nfun main { println("@) }'
check global-value E_PARSE_MISSING_INITIALIZER 1:7 'val x = value' '' '= ' \
    $'val x @42\nfun main: int = x'
check function-value E_PARSE_MISSING_BODY 1:15 'write `= value`' '' '= ' 'fun main: int @42'
check misspelt-method E_SEMANTIC 2:24 'Did you mean `double`' 'duble' 'double' \
    $'class Box(val n: int) { fun double(): int = this.n * 2 }\nfun main: int = Box(2).@()'
check immutable E_SEMANTIC 3:5 'Declare `var x`' val var \
    $'fun main: int {\n    @ x = 1\n    x = 2\n    x\n}'
grep -F 'note: `x` is declared here with `val`' "$out/immutable.log" >/dev/null
grep -Fx "  --> $out/immutable.ab:2:5" "$out/immutable.log" >/dev/null

# The next call's opening quote can end the string in the preceding call.
cat >"$out/spill.ab" <<'ABLA'
import "abla/io"
fun main {
    println("hi)
    println("there")
}
ABLA
if "$compiler" --emit-llvm "$out/spill.ab" >/dev/null 2>"$out/spill.log"; then exit 1; fi
[[ $(grep -c '^note: this string runs over several lines' "$out/spill.log") == 1 ]]
grep -Fx "  --> $out/spill.ab:3:13" "$out/spill.log" >/dev/null
sed 's/"hi)/"hi")/' "$out/spill.ab" >"$out/closed.ab"
"$compiler" --emit-llvm "$out/closed.ab" >/dev/null 2>"$out/closed.log"
cat >"$out/multiline.ab" <<'ABLA'
import "abla/io"
fun main {
    println("hi
there")
}
ABLA
"$compiler" --emit-llvm "$out/multiline.ab" >/dev/null 2>"$out/multiline.log"
if grep -F 'this string runs over several lines' "$out/closed.log" "$out/multiline.log"; then exit 1; fi

# An intrinsic has no function behind its name: this used to pass every check and fail in the LLVM module.
check intrinsic-value E_SEMANTIC 3:13 'pass a lambda' nativeStaticAllocate 'nativeStaticAllocate(8)' \
    $'import "abla/unsafe/memory/raw"\nfun main: int {\n    val f = @\n    0\n}'

# A compiler builtin called without its arguments where its import is missing: an error with its place, no panic.
cat >"$out/undeclared.ab" <<'ABLA'
compile fun early(cursor: ParserCursor): SyntaxExpression {
    compilerFunctionName()
    parserParseAblaExpression(cursor)
}
#compilerRegisterSubparser("early", early)
fun main: int = $early(42)
ABLA
status=0
"$compiler" --emit-llvm "$out/undeclared.ab" >/dev/null 2>"$out/undeclared.log" || status=$?
if [[ $status != 1 ]] || ! grep -F 'nothing in the program declares `compiler' "$out/undeclared.log" >/dev/null; then
    echo "a builtin without its import: status $status" >&2
    head -20 "$out/undeclared.log" >&2
    exit 1
fi

# A builtin without its arguments, in the program and in a subparser, which runs before its body is checked.
check take-at E_SEMANTIC 3:5 'the index of the element' 'takeAt()' 'takeAt(0)' $'fun main: int {\n    val xs = [1]\n    xs.@\n    0\n}'
for call in 'xs.takeAt()' 'xs.truncate()' 'typedCallTarget()' 'typedExpressionType()'; do
    cat >"$out/builtin.ab" <<ABLA
import "abla/compiler"
import "abla/compiler/parser"
compile fun early(cursor: ParserCursor): SyntaxExpression {
    val xs = [1]
    $call
    parserParseAblaExpression(cursor)
}
#compilerRegisterSubparser("early", early)
fun main: int = \$early(42)
ABLA
    status=0
    "$compiler" --emit-llvm "$out/builtin.ab" >/dev/null 2>"$out/builtin.log" || status=$?
    if [[ $status != 1 ]] || ! grep -Fx "  --> $out/builtin.ab:5:5" "$out/builtin.log" >/dev/null; then
        echo "$call in a subparser: status $status" >&2
        head -20 "$out/builtin.log" >&2
        exit 1
    fi
done
check private-field E_PARSE_PARAMETER_SEPARATOR 1:14 'Remove `private` here' 'private ' '' \
    $'class Ticket(@val title: string)\nfun main {}'
check private-mutable E_PARSE_PARAMETER_SEPARATOR 1:24 'Remove `private` here' 'private ' '' \
    $'class Pair(val x: int, @var y: int)\nfun main {}'

# Familiar names from other languages and indexing a byte result directly.
for guess in 'random()' 'randomInt(1, 6)' 'Math.random()' 'secureRandomBytes(1)[0] % 6'; do
    {
        if [[ $guess == secure* ]]; then echo 'import "abla/random"'; fi
        echo "fun main { val n = $guess }"
    } >"$out/random.ab"
    if "$compiler" --emit-llvm "$out/random.ab" >/dev/null 2>"$out/random.log" ||
        [[ $(grep -c '^error\[' "$out/random.log") != 1 ]] ||
        ! grep -Fq 'Import `abla/random/integer` and use `secureRandomInt(1, 6)`' "$out/random.log"; then
        cat "$out/random.log" >&2
        exit 1
    fi
done
grep -Fq 'A byte modulo 6 is biased' "$out/random.log"
cat >"$out/unrelated.ab" <<'AB'
class SecureRandomResult()
fun secureRandomBytes(n: int): SecureRandomResult = SecureRandomResult()
fun main {
    val a = secureRandomBytes(1)[0]
    val b = Math.floor(1)
    val c = randomInt("left", "right")
}
AB
if "$compiler" --emit-llvm "$out/unrelated.ab" >/dev/null 2>"$out/unrelated.log" ||
    grep -Fq 'secureRandomInt' "$out/unrelated.log"; then
    cat "$out/unrelated.log" >&2
    exit 1
fi
