#!/usr/bin/env bash
# What a subparser generates from long text is compiled in time (tools/source-fuzz/subparser.mjs found a `$regex` of 80 KB that took
# minutes). Each case below says what was quadratic and how long the compiler before took.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/compile-time-long-data"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "compile-time long data: $*" >&2; exit 1; }
# in_time NAME FILE: --emit-llvm of FILE must succeed within 20 s.
in_time() {
    local status
    set +e
    timeout -k 5 20 "$compiler" --emit-llvm "$2" > "$out/$1.ll" 2> "$out/$1.txt"
    status=$?
    set -e
    [[ $status -ne 124 && $status -ne 137 ]] || fail "$1: no answer in 20 s"
    [[ $status -eq 0 ]] || { tail -3 "$out/$1.txt" >&2; fail "$1: exit $status, expected 0"; }
}

# A subparser that generates 160000 integer literals: all have the place of its use, and lowering's type cache is indexed by place, so
# each literal's query walked all the others' entries (40000 took 4.4 s, 160000 about 70 s). 20 s here.
mkdir -p "$out/many"
cat > "$out/many/provider.ab" <<'EOF'
import "abla/compiler/parser"

fun manySum(values: array<int>): int {
    var sum = 0
    for (value in values) sum = sum + value
    sum
}

// `$many;` is 160000 integer literals passed to manySum, as a subparser that lifts a long table makes them.
compile fun manyParse(cursor: ParserCursor): SyntaxExpression {
    parserRawSkipWhitespace(cursor)
    parserRawExpect(cursor, ";")
    val values: array<SyntaxExpression> = []
    var i = 0
    while (i < 160000) {
        values.append(syntaxInteger(i % 7))
        i = i + 1
    }
    val arguments: array<SyntaxExpression> = [syntaxArray(values)]
    syntaxCall("manySum", arguments)
}

#compilerRegisterSubparser("many", manyParse)
EOF
cat > "$out/many/main.ab" <<'EOF'
import "provider.ab"

fun main: int {
    val total = $many;
    if (total > 0) 0 else 1
}
EOF
in_time many-literals "$out/many/main.ab"

# A `$regex` of a 40000-byte pattern: its compiler, run by the compile-time evaluator, reads `this.program` at each step, and the evaluator
# asked whether each field read was affine, which looks at each element of an array (40000 bytes: no answer in 20 s; with the cache of
# the case above, 20000 bytes took 31 s before either). 20 s here.
{
    printf 'import "abla/regex"\n\nfun main: int {\n    val r = $regex("item '
    head -c 40000 /dev/zero | tr '\0' 9
    printf ' ready")\n    if (r.find("item") == null) 0 else 1\n}\n'
} > "$out/long-regex.ab"
in_time long-regex "$out/long-regex.ab"
echo "compile-time long data: 160000 literals of a subparser and a \$regex of a 40000-byte pattern in time"
