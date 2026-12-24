#!/usr/bin/env bash
# A file with thousands of errors is answered in seconds. The parser searched everything it had reported so far for the nesting
# error at each new error, so the time grew with the square of the errors: 8000 lines of `val = 1` took 11 s, a 40 KB mutant of a test
# file a minute (tools/source-fuzz). The compiler is given 20 s for 16000 such lines (about 4 s now; about 45 s before).
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/parse-error-flood"
mkdir -p "$output_directory"
# A broken parameter list reads each "{ x ->" as three parameters, two with
# invalid names. Keep three examples per problem, a new token late in the
# list, and a fresh allowance in the next declaration.
{
    printf 'fun first(state'
    for ((i = 0; i < 4865; i++)); do printf '{ x -> '; done
    echo '+): void {}'
    echo 'fun second(state{ x -> { x -> { x -> { x -> ): void {}'
} > "$output_directory/parameters.ab"
log="$output_directory/parameters.txt"
status=0
timeout 20 "$compiler" --emit-llvm "$output_directory/parameters.ab" > "$log" 2>&1 || status=$?
[[ $status == 1 && $(wc -l < "$log") -lt 100 ]] || { echo "parameter recovery: status $status, $(wc -l < "$log") lines"; exit 1; }
[[ $(grep -c '^error\[' "$log") == 19 ]]
[[ $(grep -c ' --> .*parameters.ab:1:' "$log") == 10 ]]
[[ $(grep -c ' --> .*parameters.ab:2:' "$log") == 9 ]]
[[ $(grep -c '^error\[E_PARSE_PARAMETER_SEPARATOR\]' "$log") == 6 ]]
[[ $(grep -Fc 'expected token `identifier`, found `{`' "$log") == 6 ]]
[[ $(grep -Fc 'expected token `identifier`, found `->`' "$log") == 6 ]]
grep -Fq 'expected token `identifier`, found `+`' "$log"
grep -Fq '14593 more errors like this in this parameter list (missing separator)' "$log"
[[ $(grep -c '4862 more errors like this' "$log") == 2 ]]
grep -Fq '9 more errors like this in this parameter list (missing separator)' "$log"
[[ $(grep -c '1 more error like this' "$log") == 2 ]]
grep -Fq 'LLVM compilation failed: 19 parser, 0 extension, 0 semantic, 0 IR, 19 total error(s)' "$log"
echo "parameter recovery: 19 positioned errors across two lists, repetitions summarized"

# A call of a class whose parameter list holds an array asked for each element as a parameter (`1`, `]`): ten calls of a list of 176000 took
# all the memory there is. The class's errors say it; a call is still asked for the parameters that have a name.
{
    printf 'class Item([1'
    for ((i = 1; i < 20000; i++)); do printf ', 1'; done
    echo ']val value: int)'
    echo 'fun main: int {'
    for ((i = 0; i < 10; i++)); do echo "    val v$i = Item(1)"; done
    echo '    0'; echo '}'
} > "$output_directory/list-parameters.ab"
status=0
timeout 20 "$compiler" --emit-llvm "$output_directory/list-parameters.ab" > "$log" 2>&1 || status=$?
[[ $status == 1 && $(wc -l < "$log") -lt 120 ]] || { echo "list in a parameter list: status $status, $(wc -l < "$log") lines"; exit 1; }
[[ $(grep -Fc 'required parameter `value` is missing from `Item`' "$log") == 10 && $(grep -c '^error\[E_NAMED_ARGUMENT_REQUIRED\]' "$log") == 10 ]] ||
    { echo "list in a parameter list: a call asks for a parameter with no name"; exit 1; }
echo "list in a parameter list: its own errors and one for each call"

# An error whose first line is longer than what is kept of it was dropped whole, and counted as one with no diagnostic and no place.
{ printf '@export("job")\nfun job(n: int): '; printf 'q%.0s' {1..9000}; printf ' = n\nfun main: int = 0\n'; } > "$output_directory/long-name.ab"
status=0
"$compiler" --emit-llvm "$output_directory/long-name.ab" > "$log" 2>&1 || status=$?
[[ $status == 1 ]] && ! grep -Fq 'without a more specific diagnostic' "$log" && grep -Eq '^error\[E_EXPORT_ANNOTATION\].*q\.\.\.$' "$log" &&
    grep -A3 '^error\[E_EXPORT_ANNOTATION\]' "$log" | grep -F 'long-name.ab:1:1' >/dev/null || { echo "a long error line: status $status"; cut -c1-200 "$log"; exit 1; }
echo "a long error line: shortened, with its place"

# A comma missing between two lists is one error, and the parser goes on after it. A generated list after a value (`[1[1, 1, …], 2]`)
# gave two errors for each element, 180000 of them all the memory there is.
{
    echo 'fun main: int {'
    echo '    val rows = [[1, 2] [3, 4], [5, 6]]'
    echo '    val more = ['
    echo '        [1, 2]'
    echo '        [3, 4]'
    echo '    ]'
    printf '    val long = [1[1'
    for ((i = 0; i < 20000; i++)); do printf ', 1'; done
    echo '], 2]'
    echo '    rows[0, 1]'
    echo '}'
} > "$output_directory/list-commas.ab"
status=0
"$compiler" --emit-llvm "$output_directory/list-commas.ab" > "$log" 2>&1 || status=$?
[[ $status == 1 && $(grep -c '^error\[' "$log") == 4 ]] || { echo "missing list commas: status $status"; head -20 "$log" | cut -c1-200; exit 1; }
for place in 'INDEX_LIST 2:24' 'ARRAY_SEPARATOR 5:9' 'INDEX_LIST 7:18' 'INDEX_LIST 8:9'; do
    grep -A2 "^error\[E_PARSE_${place% *}\]" "$log" | grep "list-commas.ab:${place#* }\$" > /dev/null || { echo "missing list commas: no $place"; exit 1; }
done
printf 'fun main: int {\n    val rows = [[1, 2], [3, 4]]\n    rows[1][0] + [5, 6][\n        1\n    ] - 9\n}\n' > "$output_directory/list-index.ab"
"$compiler" --emit-llvm "$output_directory/list-index.ab" > /dev/null
echo "missing list commas: one error each"

source_file="$output_directory/flood.ab"
{ for ((i = 0; i < 16000; i++)); do echo 'val = 1'; done; echo 'fun main: int = 0'; } > "$source_file"
set +e
timeout -k 5 20 "$compiler" build "$source_file" -o "$output_directory/flood" > "$output_directory/out.txt" 2>&1
status=$?
set -e
[[ $status -ne 124 && $status -ne 137 ]] || { echo "parse error flood: no answer in 20 s"; exit 1; }
[[ $status -eq 1 ]] || { echo "parse error flood: exit $status, expected 1"; tail -3 "$output_directory/out.txt"; exit 1; }
errors=$(grep -c '^error\[E_PARSE_' "$output_directory/out.txt" || true)
((errors >= 16000)) || { echo "parse error flood: $errors parse errors reported, expected at least 16000"; exit 1; }
echo "parse error flood: $errors parse errors in time"

# The same for errors of the analysis: each one was placed by a scan of the file from its start (a line and column), so 8000 type errors
# took 2.8 s and 32000 more than 25 s. 30000 of them get 20 s (1.7 s now).
type_file="$output_directory/type-flood.ab"
{ echo 'fun main: int {'; for ((i = 0; i < 30000; i++)); do echo '    val x: int = "s"'; done; echo '    return 0'; echo '}'; } > "$type_file"
set +e
timeout -k 5 20 "$compiler" build "$type_file" -o "$output_directory/type-flood" > "$output_directory/type-out.txt" 2>&1
status=$?
set -e
[[ $status -ne 124 && $status -ne 137 ]] || { echo "type error flood: no answer in 20 s"; exit 1; }
[[ $status -eq 1 ]] || { echo "type error flood: exit $status, expected 1"; tail -3 "$output_directory/type-out.txt"; exit 1; }
errors=$(grep -c '^error\[E_SEMANTIC' "$output_directory/type-out.txt" || true)
((errors >= 30000)) || { echo "type error flood: $errors errors reported, expected at least 30000"; exit 1; }
echo "type error flood: $errors errors in time"

# And errors on one very long line: the column of each was counted from the start of its line, so the 100000 unknown names of one array
# literal (a 300 KB line) took the square of its length (over a minute); `build` of the 100001 errors takes about 7 s now (67 µs for each error, linear: 25000
# names 2 s, 200000 13 s; the static compiler the same), so it gets 90 s: 20 s was a 3x margin that a loaded CI runner used up (release run 47206260179).
long_file="$output_directory/long-line.ab"
{ echo 'fun main: int {'; printf '    val a = [u'; for ((i = 0; i < 100000; i++)); do printf ', u'; done; echo ']'; echo '    return 0'; echo '}'; } > "$long_file"
set +e
timeout -k 5 90 "$compiler" build "$long_file" -o "$output_directory/long-line" > "$output_directory/long-out.txt" 2>&1
status=$?
set -e
[[ $status -ne 124 && $status -ne 137 ]] || { echo "long line of errors: no answer in 90 s"; exit 1; }
[[ $status -eq 1 ]] || { echo "long line of errors: exit $status, expected 1"; tail -3 "$output_directory/long-out.txt"; exit 1; }
errors=$(grep -c '^error\[E_SEMANTIC' "$output_directory/long-out.txt" || true)
((errors >= 100000)) || { echo "long line of errors: $errors errors reported, expected at least 100000"; exit 1; }
echo "long line of errors: $errors errors in time"

# And the same unknown name in 60000 separate statements: each error searched every name code could reach for one to suggest (did you mean ...), the
# locals among them, so 25000 of them took 17 s and 100000 more than 150 s. The first few hundred searches are made now; 60000 are about 6 s.
many_file="$output_directory/many-names.ab"
{ echo 'fun main: int {'; for ((i = 0; i < 60000; i++)); do echo "    val v$i = u"; done; echo '    return 0'; echo '}'; } > "$many_file"
set +e
timeout -k 5 60 "$compiler" build "$many_file" -o "$output_directory/many-names" > "$output_directory/many-out.txt" 2>&1
status=$?
set -e
[[ $status -ne 124 && $status -ne 137 ]] || { echo "unknown names, one per statement: no answer in 60 s"; exit 1; }
[[ $status -eq 1 ]] || { echo "unknown names, one per statement: exit $status, expected 1"; tail -3 "$output_directory/many-out.txt"; exit 1; }
errors=$(grep -c '^error\[E_SEMANTIC' "$output_directory/many-out.txt" || true)
((errors >= 60000)) || { echo "unknown names, one per statement: $errors errors reported, expected at least 60000"; exit 1; }
echo "unknown names, one per statement: $errors errors in time"

# The did-you-mean searches are limited to the first 300 of each file, so the suggestions survive under the limit and stop at it: n distinct near misses (`wrod<hex>`
# for `word<hex>`; the build prints one help line for each distinct suggestion) give n suggestions up to 300, and exactly 300 of 400. In a second module the
# first file's count does not use up the second's.
near_misses() { # near_misses COUNT: a function with COUNT names and COUNT near misses of them
    local count=$1 i hex
    echo 'fun main: int {'
    for ((i = 0; i < count; i++)); do hex=$(printf '%08x' $(((i * 2654435761) & 4294967295))); echo "    val word$hex = $i"; done
    for ((i = 0; i < count; i++)); do hex=$(printf '%08x' $(((i * 2654435761) & 4294967295))); echo "    val use$i = wrod$hex"; done
    echo '    return 0'; echo '}'
}
suggestions() { # suggestions FILE EXPECTED
    local file=$1 expected=$2 actual
    "$compiler" build "$file" -o "$output_directory/near" > "$output_directory/near-out.txt" 2>&1 || true
    actual=$(grep -c '^help: .*did you mean' "$output_directory/near-out.txt" || true)
    [[ $actual == "$expected" ]] || { echo "did-you-mean: $actual suggestions in $file, expected $expected"; exit 1; }
}
near_misses 250 > "$output_directory/near-250.ab"; suggestions "$output_directory/near-250.ab" 250
near_misses 400 > "$output_directory/near-400.ab"; suggestions "$output_directory/near-400.ab" 300
# Two files of 200 near misses each (the entry file imports the other): 400 suggestions, the imported file's errors do not use up the entry file's.
mkdir -p "$output_directory/near-modules"
{ echo 'import "./b.ab"'; near_misses 200 | sed 's/return 0/return bFun()/'; } > "$output_directory/near-modules/main.ab"
near_misses 200 | sed 's/^fun main: int {/fun bFun(): int {/; s/word/bord/; s/wrod/brod/; s/use\([0-9]*\) =/buse\1 =/' > "$output_directory/near-modules/b.ab"
suggestions "$output_directory/near-modules/main.ab" 400
echo "did-you-mean: 250 suggestions of 250 near misses, 300 of 400, 200 and 200 in two files"
