#!/usr/bin/env bash
# Formatter CLI, syntax-field drift guards and deliberate preservation failures.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out="$root/build/formatter-tests"
rm -rf "$out"
mkdir -p "$out"
cases="$root/tests/cases/formatter"
CR=$(printf '\r')

fail() { echo "formatter: $*" >&2; exit 1; }

# fmt STATUS STDIN OUTPUT ARGS...: run `fmt`, require the exit status, keep stdout.
fmt() {
    local want=$1 input=$2 output=$3 status=0
    shift 3
    "$compiler" fmt "$@" < "$input" > "$output" 2> "$out/stderr" || status=$?
    [[ $status -eq $want ]] || { cat "$out/stderr" >&2; fail "fmt $* returned $status, expected $want"; }
}
is() { printf "%b" "$2" > "$out/is.expected"; cmp -s "$1" "$out/is.expected" || fail "$3"; }
same() { cmp -s "$1" "$2" || fail "$3"; }
mode() { ls -l "$1" | cut -c1-10; }

for fixture in "$cases"/*.input.ab; do
    name=${fixture##*/}
    expected="$cases/${name/.input./.expected.}"
    fmt 0 "$fixture" "$out/formatted" -
    same "$out/formatted" "$expected" "$name: output differs from golden"
    fmt 0 "$out/formatted" "$out/again" -
    same "$out/again" "$out/formatted" "$name: formatting is not idempotent"
    differs=0
    cmp -s "$fixture" "$out/formatted" || differs=1
    fmt "$differs" "$fixture" "$out/check" --check -
    if [[ $differs -eq 1 ]]; then [[ -s "$out/check" ]] || fail "$name: --check - printed no diff"
    else [[ ! -s "$out/check" ]] || fail "$name: --check - printed a diff for formatted input"; fi
    target="$out/$name"
    cp "$fixture" "$target"
    chmod 600 "$target"
    fmt "$differs" /dev/null "$out/diff" --check "$target"
    if [[ -s "$out/diff" ]]; then
        git apply --check --unsafe-paths -p0 - < "$out/diff" || fail "$name: --check diff does not apply"
    elif [[ $differs -eq 1 ]]; then
        fail "$name: --check on a file printed no diff"
    fi
    same "$target" "$fixture" "$name: --check modified the file"
    fmt 0 /dev/null "$out/none" "$target"
    same "$target" "$expected" "$name: in-place format differs from golden"
    [[ $(mode "$target") == -rw------- ]] || fail "$name: mode changed to $(mode "$target")"
    fmt 0 /dev/null "$out/check2" --check "$target"
    [[ ! -s "$out/check2" ]] || fail "$name: --check printed a diff after formatting"
    echo "formatter: ${name%.input.ab} golden, stdin, check, idempotence and mode passed"
done
# A tag-form subparser invocation whose text holds `;`, `,` and `&amp;` is kept as written (it was refused as a syntax error: the invocation
# ended at the first `;`), also over lines while a tag is open.
fmt 0 "$root/tests/cases/xml-literal/main.ab" "$out/xml-literal" -
fmt 0 "$out/xml-literal" "$out/xml-literal-again" -
same "$out/xml-literal-again" "$out/xml-literal" "xml-literal/main.ab: formatting is not idempotent"
grep -qF '{message} &amp; &#xE9;</data>' "$out/xml-literal" || fail "xml-literal/main.ab: the invocation's text changed"

# HTML void elements end at '>'. The same names can enclose text in XML,
# SVG, MathML and a custom tag provider. Compare what the programs print.
fmt 0 "$cases/void-tags.ab" "$out/void.ab" -
fmt 0 "$out/void.ab" "$out/void-again.ab" -
same "$out/void.ab" "$out/void-again.ab" 'void tags: formatting is not idempotent'
"$compiler" build "$cases/void-tags.ab" --fast -o "$out/before"
"$compiler" build "$out/void.ab" --fast -o "$out/after"
"$out/before" > "$out/before.txt"
"$out/after" > "$out/after.txt"
same "$out/before.txt" "$out/after.txt" 'void tags: formatting changed the rendered output'

# Formatting is a parser-only command, independent of an installed sysroot.
printf 'fun main:int=0\n' > "$out/short.ab"
status=0
(cd "$out" && env -u ABLA_SYSROOT -u ABLA_STDLIB "$compiler" fmt - < short.ab > sysroot.out 2> sysroot.err) || status=$?
[[ $status -eq 0 ]] || { cat "$out/sysroot.err" >&2; fail "fmt without a sysroot returned $status"; }
is "$out/sysroot.out" 'fun main: int = 0\n' "fmt without a sysroot printed the wrong output"

# One width setting, stable break priority, all breakable lines within width.
wide='fun main(): int = value0'
for ((i = 1; i < 40; i++)); do wide+=" + value$i"; done
printf '%s\n' "$wide" > "$out/wide.ab"
for width in 40 60 100 240; do
    fmt 0 "$out/wide.ab" "$out/w1" --width "$width" -
    LC_ALL=C awk -v w="$width" 'length($0) > w { exit 1 }' "$out/w1" || fail "width $width: a line is too long"
    fmt 0 "$out/w1" "$out/w2" --width "$width" -
    same "$out/w2" "$out/w1" "width $width: not idempotent"
done
printf '// %s\n' "$(printf 'unbreakable-comment-%.0s' {1..15})" > "$out/comment.ab"
fmt 0 "$out/comment.ab" "$out/w1" --width 40 -
same "$out/w1" "$out/comment.ab" "an unbreakable comment changed"
items='0'
for ((i = 1; i < 1000; i++)); do items+=", $i"; done
printf 'fun main(): int { val xs = [%s]; xs.size }\n' "$items" > "$out/array.ab"
fmt 0 "$out/array.ab" "$out/w1" --width 60 -
fmt 0 "$out/w1" "$out/w2" --width 60 -
same "$out/w2" "$out/w1" "long array: not idempotent"
# Generic type commas are not parameter separators and must remain on their line.
printf 'fun choose(first: Map<string, array<int>>, second: Map<string, array<int>>, third: int): int = third\n' > "$out/signature.ab"
fmt 0 "$out/signature.ab" "$out/w1" --width 40 -
grep -qF 'Map<string, array<int>>' "$out/w1" || fail "a generic type was split"
fmt 0 "$out/w1" "$out/w2" --width 40 -
same "$out/w2" "$out/w1" "generic signature: not idempotent"
echo 'formatter: width limits, long arrays, generic roles and unbreakable comments passed'

# Comment and raw-literal bytes must survive CRLFs exactly.
printf '/* exact\r\n  body */\r\nval x = """\r\n  raw\r\n  """\r\n' > "$out/raw.ab"
fmt 0 "$out/raw.ab" "$out/raw.out" -
# CR -> '<', LF -> '>' so the multi-line spans can be matched as one line.
tr '\r\n' '<>' < "$out/raw.out" > "$out/raw.flat"
grep -qF '/* exact<>  body */' "$out/raw.flat" || fail "CRLF comment bytes changed"
grep -qF '"""<>  raw<>  """' "$out/raw.flat" || fail "CRLF raw literal bytes changed"

# A vendored copy is immutable during directory traversal. A project may
# also have its own sources under vendor, and can explicitly select a copy.
project="$out/project"
copy="$project/vendor/dep"
own="$project/vendor/local"
mkdir -p "$copy" "$own"
echo abc >"$copy/.abla-revision"
echo def >"$copy/.abla-digest"
echo 'fun main:int=0' >"$copy/main.ab"
cp "$copy/main.ab" "$own/main.ab"
fmt 1 /dev/null "$out/vendor.diff" --check "$project"
grep -F 'vendor/local/main.ab' "$out/vendor.diff" >/dev/null
if grep -F 'vendor/dep/' "$out/vendor.diff"; then fail 'checked a vendored copy'; fi
fmt 0 /dev/null "$out/none" "$project"
is "$copy/main.ab" 'fun main:int=0\n' 'changed a vendored copy'
is "$own/main.ab" 'fun main: int = 0\n' 'ignored project sources in vendor'
fmt 0 /dev/null "$out/none" --check "$project"
fmt 1 /dev/null "$out/vendor.diff" --check "$copy"
fmt 0 /dev/null "$out/none" "$copy"
is "$copy/main.ab" 'fun main: int = 0\n' 'ignored explicit vendor operand'

# Build API modules are source, while generated build output stays untouched.
selection="$out/selection"
mkdir -p "$selection/stdlib/abla/build" "$selection/build"
printf 'fun main:int=0\n' > "$selection/stdlib/abla/build/entry.ab"
printf 'fun main:int=0\n' > "$selection/build/generated.ab"
fmt 0 /dev/null "$out/none" "$selection"
is "$selection/stdlib/abla/build/entry.ab" 'fun main: int = 0\n' "a build API module was not formatted"
is "$selection/build/generated.ab" 'fun main:int=0\n' "generated build output was touched"

# Apply the diff to fresh files and compare bytes, including every file in
# a multi-file patch. Keep Git from discovering the enclosing repository.
(
    cd "$out"
    export GIT_CEILING_DIRECTORIES="$out"
    gnu_patch=patch
    if ! patch --version 2>/dev/null | grep 'GNU patch' >/dev/null; then gnu_patch=gpatch; fi
    dirty=$'fun  main: int=0\n'
    clean='fun main: int = 0'
    diff_case() {
        local dir=$1 text=$2 file
        shift 2
        mkdir -p "$dir/reference"
        for file in "$@"; do
            mkdir -p "$dir/reference/$(dirname "$file")"
            printf '%s' "$text" > "$dir/reference/$file"
        done
        cp -R "$dir/reference" "$dir/git"
        cp -R "$dir/reference" "$dir/patch"
        (cd "$dir/reference" && fmt 1 /dev/null "$out/$dir/diff" --check "$@" && fmt 0 /dev/null "$out/none" "$@")
        (cd "$dir/git" && git apply -p0 - < ../diff) || fail "$dir: git apply failed"
        for file in "$@"; do same "$dir/git/$file" "$dir/reference/$file" "$dir: git result"; done
        # GNU patch recognises a quoted newline but cannot rename its temporary file to it.
        if [[ $dir != newline ]]; then
            (cd "$dir/patch" && "$gnu_patch" --batch -s -p0 < ../diff) || fail "$dir: GNU patch failed"
            for file in "$@"; do same "$dir/patch/$file" "$dir/reference/$file" "$dir: patch result"; done
        fi
    }
    diff_case plain "$dirty" main.ab
    diff_case nested "$dirty" src/main.ab
    diff_case utf8 "$dirty" 'café/🍋.ab'
    grep -Fxq -- '--- main.ab' plain/diff || fail "quoted a plain path"
    grep -Fxq -- '+++ café/🍋.ab' utf8/diff || fail "quoted plain UTF-8"
    diff_case spaces "$dirty" 'a b.ab'
    diff_case dirspace "$dirty" 'my app/src/main.ab'
    diff_case both "$dirty" 'café 🍋.ab'
    diff_case tab "$dirty" $'tab\tname.ab'
    diff_case newline "$dirty" $'line\nname.ab'
    diff_case quote "$dirty" '"say hi".ab'
    diff_case backslash "$dirty" 'back\ name.ab'
    diff_case trailing "$dirty" 'name.ab '
    diff_case crlf $'fun  main: int=0\r\n' main.ab
    diff_case raw $'fun  main {\r\nval text= """\r\n    a\r\n    b\r\n    """\r\n}\r\n' raw.ab
    diff_case eof "$clean" main.ab
    diff_case nofinal 'fun  main: int=0' main.ab
    diff_case empties $'\n\n\n' main.ab
    diff_case context $'// a\n// b\n// c\n// d\nfun  main: int=0\n// e\n// f\n// g\n// h\n' main.ab
    diff_case removed "$clean"$'\n\n\n\n' main.ab
    diff_case mixed "$clean"$'\r\nfun  main: int=0' main.ab
    diff_case multi "$dirty" a.ab 'src/🍋.ab' src/x.ab
    diff_case multispaces "$dirty" z.ab 'src/a b.ab' 'src/é.ab'
    diff_case controls "$dirty" $'a\r\001\177.ab'
)

# Newline-at-EOF diffs and exact opaque bytes, including CRLF raw/comment text.
eof=0
for text in '' '\n\n' 'fun main:int=0' '// comment\r\nfun main:int=0\r\n' \
            '/* exact\r\n  body */\r\nfun main:int=0\r\n'; do
    eof=$((eof + 1))
    printf "$text" > "$out/eof$eof.ab"
    fmt 0 "$out/eof$eof.ab" "$out/w1" -
    fmt 0 "$out/w1" "$out/w2" -
    same "$out/w2" "$out/w1" "newline case $eof: not idempotent"
done

valid="$out/000-valid.ab"
invalid="$out/999-invalid.ab"
printf 'fun main:int=0\n' > "$valid"
printf 'fun broken( {\n' > "$invalid"
fmt 2 /dev/null "$out/w1" "$valid" "$invalid"
[[ ! -s "$out/w1" ]] || fail "invalid input produced stdout"
fmt 2 "$invalid" "$out/w1" -
[[ ! -s "$out/w1" ]] || fail "invalid stdin produced stdout"
is "$valid" 'fun main:int=0\n' "a valid file was written beside an invalid one"
is "$invalid" 'fun broken( {\n' "an invalid file was written"
# fmt does not execute a raw provider. Its delimiter error belongs at
# the opening brace of the opaque invocation, not the end of the file.
prefix='fun main(): int = $cycleTest '
printf '%s%s\n' "$prefix" '{it"s } text `!!}' > "$out/opaque.ab"
fmt 2 "$out/opaque.ab" "$out/w1" -
[[ ! -s "$out/w1" ]] && grep -Fq 'error[E_PARSE_UNCLOSED_DELIMITER]' "$out/stderr" &&
    grep -Fxq "source[parser]:<memory>:${#prefix}:$((${#prefix} + 1))" "$out/stderr" ||
    fail "opaque invocation: expected a refusal at the opening brace"
fmt 2 /dev/null "$out/w1" --width 0 "$valid"
fmt 2 /dev/null "$out/w1" --unknown "$valid"
: > "$out/empty"
fmt 2 "$out/empty" "$out/w1" - "$valid"
ln -s 000-valid.ab "$out/symbolic.ab"
fmt 2 /dev/null "$out/w1" "$out/symbolic.ab"
[[ -L "$out/symbolic.ab" ]] || fail "a symbolic link was replaced"
is "$valid" 'fun main:int=0\n' "a symbolic link target was rewritten"

# A dangling dot is incomplete even when the editor can type its receiver.
printf 'class Rate(val cents: int)\nfun main: int {\n val r = Rate(7)\n val b = r.\n return 0\n}\n' > "$out/dot.ab"
fmt 2 "$out/dot.ab" "$out/dot.out" -
[[ ! -s "$out/dot.out" ]] || fail 'formatted an unfinished member'
if "$compiler" --emit-llvm "$out/dot.ab" >/dev/null 2>"$out/dot.err"; then fail 'accepted an unfinished member'; fi
grep -Fq 'error[E_PARSE_EXPECTED_TOKEN]' "$out/dot.err" || { cat "$out/dot.err" >&2; fail "wrong dangling-dot diagnostic"; }
grep -Fq '1 parser, 0 extension, 0 semantic, 0 IR, 1 total error(s)' "$out/dot.err" || { cat "$out/dot.err" >&2; fail "wrong dangling-dot diagnostic"; }

# This guard fails when a new parser field has no explicit comparison policy.
# isolatedMemberDot only occurs on a parse error, which fmt rejects before comparison.
# suggestionSource is set by the semantic pipeline, after parsing. fmt compares plain parses, where it is empty.
# check_fields PARSER FORMATTER: print every field with no comparison policy.
check_fields() {
    local parser=$1 formatter=$2 cls function positions field
    while IFS='|' read -r cls function positions; do
        awk -v cls="$cls" '
            $0 ~ "^class " cls "\\(" { inside = 1; next }
            inside && /^\)/ { exit }
            inside && match($0, /^[ \t]*(val|var)[ \t]+[A-Za-z0-9_]+:/) {
                s = substr($0, RSTART, RLENGTH); sub(/^[ \t]*(val|var)[ \t]+/, "", s); sub(/:$/, "", s); print s
            }' "$parser" > "$out/fields"
        [[ -s "$out/fields" ]] || echo "$cls: no fields found"
        awk -v f="fun $function(" '
            !started && index($0, f) { started = 1; print; next }
            started && /^fun / { exit }
            started { print }' "$formatter" > "$out/function-body"
        [[ -s "$out/function-body" ]] || echo "$function: body not found"
        while read -r field; do
            case " $positions " in *" $field "*) continue ;; esac
            grep -qF "left.$field" "$out/function-body" && grep -qF "right.$field" "$out/function-body" \
                || echo "$cls.$field"
        done < "$out/fields"
    done <<'LIST'
BootstrapExpression|bootstrapFormatExpressionEqual|begin end
BootstrapDeclaration|bootstrapFormatDeclarationEqual|begin end generatedOriginBegin generatedOriginEnd annotationBegins annotationEnds
BootstrapParseResult|bootstrapFormatAstEqual|stackDepthStoppedSources subparserSpans subparserUses isolatedMemberDot suggestionSource
LIST
}
unguarded=$(check_fields "$root/src/parser.ab" "$root/src/formatter.ab")
[[ -z $unguarded ]] || fail "parser fields without a formatter comparison policy: $unguarded"
# Negative control: a parser copy with one extra field must be reported.
sed 's/^class BootstrapExpression(/&\n    val driftProbe: int,/' "$root/src/parser.ab" > "$out/parser-drift.ab"
[[ $(check_fields "$out/parser-drift.ab" "$root/src/formatter.ab") == 'BootstrapExpression.driftProbe' ]] \
    || fail "the parser-field guard missed an added field"

# A string left open at the end of a line of code is a syntax error, as on a line of its own (the parser skips the rest of a one-line declaration
# unread, so the formatter once called it "significant tokens changed").
for text in 'fun main: int = 0 "open' 'fun main: int = 0 "open\n' 'val text = "open'; do
    printf "$text" > "$out/open-string.ab"
    status=0
    "$compiler" fmt - < "$out/open-string.ab" > "$out/open-string.out" 2> "$out/open-string.err" || status=$?
    [[ $status -eq 2 && ! -s "$out/open-string.out" ]] || fail "an open string ($text) returned $status"
    grep -q 'input has syntax errors' "$out/open-string.err" || fail "an open string ($text): $(head -2 "$out/open-string.err")"
done
program="$out/guard"
"$compiler" build "$cases/guard.ab" -o "$program" --fast --no-cache
expected_files=$(find "$root/src" "$root/stdlib" -name '*.ab' | wc -l | tr -d ' ')
status=0
ABLA_FORMATTER_EXPECTED_FILES=$expected_files "$program" || status=$?
[[ $status -eq 42 ]] || fail "preservation negatives returned $status"
echo 'formatter: token/AST/comment/idempotence negative controls and invalid-input no-write passed'

# Execute both sides of the newline-sensitive control fixture too.
for suffix in input expected; do
    "$compiler" build "$cases/control.$suffix.ab" -o "$out/control-$suffix" --fast --no-cache
    status=0
    "$out/control-$suffix" > "$out/control-$suffix.out" 2> "$out/control-$suffix.err" || status=$?
    [[ $status -eq 2 && ! -s "$out/control-$suffix.out" && ! -s "$out/control-$suffix.err" ]] \
        || fail "control $suffix returned $status or printed output"
done
echo 'formatter: original/formatted control-flow executions agree'
