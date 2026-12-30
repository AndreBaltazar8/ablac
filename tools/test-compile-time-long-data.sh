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
# in_time NAME FILE SECONDS: --emit-llvm of FILE must succeed within SECONDS, at least 10 times what it takes on a free slot (GitHub's runners
# are 3 to 5 times slower under the suite's load: many-keys ran past 30 s there, 6 s on a slot) and under what the compiler before took;
# the time it took is printed.
in_time() {
    local status begin=$SECONDS
    set +e
    timeout -k 5 "$3" "$compiler" --emit-llvm "$2" > "$out/$1.ll" 2> "$out/$1.txt"
    status=$?
    set -e
    [[ $status -ne 124 && $status -ne 137 ]] || fail "$1: no answer in $3 s"
    [[ $status -eq 0 ]] || { tail -3 "$out/$1.txt" >&2; fail "$1: exit $status, expected 0"; }
    echo "compile-time long data: $1 in $((SECONDS - begin)) s (limit $3 s)"
}

# A subparser that generates 160000 integer literals: all have the place of its use, and lowering's type cache is indexed by place, so
# each literal's query walked all the others' entries (40000 took 4.4 s, 160000 58 s). 2 s now on a free slot; 40 s here.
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
in_time many-literals "$out/many/main.ab" 40

# The same with 160000 sums of two calls (a `$json` array is calls): their types do take cache entries, and while the array was typed each
# query walked the entries of all the elements before it (164 s on a busy machine). 10 s now on a slot; 100 s here.
mkdir -p "$out/calls"
sed -e 's/^fun manySum/fun manyOne(value: int): int = value\n\n&/' -e 's/"many"/"calls"/; s/`\$many;`/`$calls;`/; s/integer literals/sums/' \
    -e 's/values\.append(syntaxInteger(i % 7))/values.append(syntaxBinary("+", syntaxCall("manyOne", [syntaxInteger(i % 7)]), syntaxCall("manyOne", [syntaxInteger(i % 5)])))/' "$out/many/provider.ab" > "$out/calls/provider.ab"
sed 's/\$many;/$calls;/' "$out/many/main.ab" > "$out/calls/main.ab"
grep -q 'syntaxCall("manyOne"' "$out/calls/provider.ab" || fail "many-calls: the provider makes no calls"
in_time many-calls "$out/calls/main.ab" 100

# A subparser that reads a field holding a 60000-element array at each step, as the compiler of a `$regex` reads `this.program` (a
# 40000-byte pattern took 113 s): the compile-time evaluator asked whether each field read was affine, which looks at each element of an
# array (no answer in 60 s). 1 s now on a free slot; 30 s here.
mkdir -p "$out/fieldsum"
cat > "$out/fieldsum/provider.ab" <<'EOF'
import "abla/compiler/parser"

class FieldHolder(val items: array<int>)

// `$fieldsum;` is the sum of a 60000-element array that the subparser reads through a field at each step.
compile fun fieldSumParse(cursor: ParserCursor): SyntaxExpression {
    parserRawSkipWhitespace(cursor)
    parserRawExpect(cursor, ";")
    val holder = FieldHolder([])
    var i = 0
    while (i < 60000) {
        holder.items.append(i % 7)
        i = i + 1
    }
    var sum = 0
    var j = 0
    while (j < holder.items.size) {
        sum = sum + holder.items[j]
        j = j + 1
    }
    syntaxInteger(sum)
}

#compilerRegisterSubparser("fieldsum", fieldSumParse)
EOF
printf 'import "provider.ab"\n\nfun main: int {\n    val total = $fieldsum;\n    if (total == 179994) 0 else 1\n}\n' > "$out/fieldsum/main.ab"
in_time field-reads "$out/fieldsum/main.ab" 30

# A `$regex` pattern is at most 16384 bytes (the evaluator compiles it at about 0.18 ms a byte): one of 16384 is compiled in time (3 s now on
# a free slot, 13 s on a loaded runner; 40 s here), and one of 16385 is refused with that, at its place.
regex() { printf 'import "abla/regex"\n\nfun main: int {\n    val r = $regex("'; head -c "$1" /dev/zero | tr '\0' 9; printf '")\n    if (r.find("9") == null) 1 else 0\n}\n'; }
regex 16384 > "$out/longest-regex.ab"
in_time longest-regex "$out/longest-regex.ab" 40
regex 16385 > "$out/too-long-regex.ab"
set +e
timeout -k 5 20 "$compiler" --emit-llvm "$out/too-long-regex.ab" > /dev/null 2> "$out/too-long-regex.txt"
status=$?
set -e
[[ $status -eq 1 ]] || fail "too-long-regex: exit $status, expected 1"
grep -A2 'a \$regex pattern is at most 16384 bytes; this one is 16385' "$out/too-long-regex.txt" | grep -- '--> .*too-long-regex.ab:4:' > /dev/null ||
    fail "too-long-regex: no refusal of the pattern's length at its place: $(head -c 200 "$out/too-long-regex.txt")"

# A `$jsons` object of 12000 keys, and one of a key repeated 3000 times: the subparser looked for each key in a list of the ones before
# it, so 15000 keys ran past the evaluation's step limit, and reported a key repeated n times about n²/2 times (5000 repeats: 9 GB, no
# answer in a minute). The first is emitted in 90 s (6 s now on a free slot); the second is refused in 30 s (1 s now) with one error for
# each repeat (the error count fails the compiler before whatever its time).
{
    printf 'import "abla/json"\n\nfun main: int {\n    val v = $jsons {'
    for ((i = 0; i < 12000; i++)); do printf '"k%d": %d, ' "$i" "$i"; done
    printf '"end": 1}\n    if (v.size > 0) 0 else 1\n}\n'
} > "$out/many-keys.ab"
in_time many-keys "$out/many-keys.ab" 90
{
    printf 'import "abla/json"\n\nfun main: int {\n    val v = $jsons {'
    for ((i = 0; i < 3000; i++)); do printf '"status": 200, '; done
    printf '"end": 1}\n    if (v.size > 0) 0 else 1\n}\n'
} > "$out/repeated-key.ab"
limit=30
begin=$SECONDS
set +e
timeout -k 5 "$limit" "$compiler" --emit-llvm "$out/repeated-key.ab" > /dev/null 2> "$out/repeated-key.txt"
status=$?
set -e
[[ $status -ne 124 && $status -ne 137 ]] || fail "repeated-key: no answer in $limit s"
[[ $status -eq 1 ]] || fail "repeated-key: exit $status, expected 1"
repeats=$(grep -c '^error\[E_SUBPARSER_FAILURE\]: duplicate key "status"' "$out/repeated-key.txt" || true)
[[ $repeats -eq 2999 ]] || fail "repeated-key: $repeats duplicate-key errors, expected 2999 (one for each repeat)"
echo "compile-time long data: repeated-key in $((SECONDS - begin)) s (limit $limit s)"
echo "compile-time long data: 160000 literals and 160000 sums of calls of a subparser, 60000 field reads in a subparser, a \$regex of 16384 bytes and \$jsons objects of 12000 keys and of 3000 repeats in time; a \$regex of 16385 bytes refused at its place"
