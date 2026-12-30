#!/usr/bin/env bash
# A build the import graph has already refused runs none of the program's own compile-time code (STAGED-AFTER-REFUSAL): tests/cases/
# staged-refusal/main.ab imports a module that does not exist and has a subparser handler that would fail; only the import error is
# reported. control.ab is the same program without the import: its handler runs and fails, so the check cannot pass for want of a handler.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/staged-after-refusal"
rm -rf -- "$out"
mkdir -p "$out"
fail() { echo "staged after refusal: $*" >&2; exit 1; }
cd "$project_root"

status=0
"$compiler" --emit-llvm tests/cases/staged-refusal/control.ab > "$out/control.ll" 2> "$out/control.err" || status=$?
(( status != 0 )) || fail "the control built"
# (Any error of the handler names it.)
grep -Fq 'subparser' "$out/control.err" && grep -Fq '`parseBoom`' "$out/control.err" || { cat "$out/control.err" >&2; fail "the control's handler did not run and fail"; }

for tier in interp jit; do
    status=0
    ABLA_COMPILE_EVAL=$tier "$compiler" --emit-llvm tests/cases/staged-refusal/main.ab > "$out/main-$tier.ll" 2> "$out/main-$tier.err" || status=$?
    (( status != 0 )) || fail "the refused build ($tier) built"
    grep -q 'error\[E_IMPORT_NOT_FOUND\]' "$out/main-$tier.err" || { cat "$out/main-$tier.err" >&2; fail "the import error is missing ($tier)"; }
    if grep -Fq '`parseBoom`' "$out/main-$tier.err"; then
        cat "$out/main-$tier.err" >&2
        fail "the program's subparser handler ran after the graph was refused ($tier)"
    fi
done
# A `#compiler.transform` is the program's own compile-time code too: transform-control.ab (no bad import) runs it, and it fails; transform.ab
# (the same, with the bad import) reports only the import.
status=0
"$compiler" --emit-llvm tests/cases/staged-refusal/transform-control.ab > "$out/transform-control.ll" 2> "$out/transform-control.err" || status=$?
(( status != 0 )) || fail "the transform control built"
grep -q 'error\[E_COMPILER_TRANSFORM_ANNOTATION\]' "$out/transform-control.err" || { cat "$out/transform-control.err" >&2; fail "the control's transform did not run and fail"; }
for tier in interp jit; do
    status=0
    ABLA_COMPILE_EVAL=$tier "$compiler" --emit-llvm tests/cases/staged-refusal/transform.ab > "$out/transform-$tier.ll" 2> "$out/transform-$tier.err" || status=$?
    (( status != 0 )) || fail "the refused transform build ($tier) built"
    grep -q 'error\[E_IMPORT_NOT_FOUND\]' "$out/transform-$tier.err" || { cat "$out/transform-$tier.err" >&2; fail "the import error is missing ($tier)"; }
    if grep -q 'E_COMPILER_TRANSFORM_ANNOTATION' "$out/transform-$tier.err"; then
        cat "$out/transform-$tier.err" >&2
        fail "the program's transform ran after the graph was refused ($tier)"
    fi
done
# A file that doesn't parse runs none of its own compile-time code either: no transform it asks for or declares, no subparser it declares. Every parse
# error is reported and nothing follows from what didn't run. Each case also runs without its error, where the code must run.
p="$out/parse"
mkdir -p "$p"
transform='import "abla/io"
import "abla/compiler"
compile fun gen(): void {
    println("RAN")
    compiler.generateModule("made", "class Made(val a: int, val b: int)\nfun made(first: int, second: int): int = first")
}'
subparser='import "abla/io"
import "abla/compiler"
import "abla/compiler/parser"
compile fun early(c: ParserCursor): SyntaxExpression {
    println("RAN")
    parserParseAblaExpression(c)
}
#compilerRegisterSubparser("early", early)'
uses='fun use(m: Made): int = m.a
fun main: int = made(second = 1, first = 2) + use(Made(b = 1, a = 2))'
printf '%s\n%s\n@\n%s\n' "$transform" '#compiler.transform(gen)' "$uses" > "$p/own.in"
printf '%s\n@\n' "$transform" > "$p/transforms.in"
printf '%s\n%s\n%s\n' 'import "abla/compiler"
import "./transforms.ab"' '#compiler.transform(gen)' "$uses" > "$p/imported.in"
printf '%s\n@\n%s\n' "$subparser" 'val y = $early(1)
fun main: int = y' > "$p/own-subparser.in"
printf '%s\n@\n' "$subparser" > "$p/subparsers.in"
printf '%s\n' 'import "./subparsers.ab"
val y = $early(1)
fun main: int = y' > "$p/imported-subparser.in"
# (Read as Abla, `$box()` ends the string too soon, and the brackets it leaves open are reported where they opened, before the `$box`.)
printf '%s\n' 'import "abla/io"
import "abla/compiler/parser"
compile fun box(c: ParserCursor): SyntaxExpression {
    println("RAN")
    parserExpect(c, "(")
    parserExpect(c, ")")
    syntaxInteger(3)
}
#compilerRegisterSubparser("box", box)
@
fun main {
    println("${$box()}")
}' > "$p/own-text.in"
for kind in good bad; do
    for source in "$p"/*.in; do
        if [[ $kind == good ]]; then sed '/^@$/d' "$source"; else sed 's/^@$/fun one = = 3\nfun two = = 4/' "$source"; fi > "${source%.in}.ab"
    done
    for name in own imported own-subparser imported-subparser own-text; do
        status=0
        "$compiler" --emit-llvm "$p/$name.ab" > "$p/$name.out" 2>&1 || status=$?
        if [[ $kind == good ]]; then
            (( status == 0 )) && grep -aq '^RAN' "$p/$name.out" || { grep -a -A3 '^error' "$p/$name.out" >&2; fail "$name: its compile-time code did not run"; }
        else
            (( status != 0 )) && ! grep -aq '^RAN' "$p/$name.out" || fail "$name: compile-time code of a file that doesn't parse ran"
            # (own-text's unread `$box()` leaves its string open, which adds errors of its own.)
            [[ $(grep -c '^error\[E_PARSE_EXPRESSION\]' "$p/$name.out") == 2 && ($name == own-text || $(grep -c '^error\[' "$p/$name.out") == 2) ]] ||
                { cat "$p/$name.out" >&2; fail "$name: not the file's two parse errors alone"; }
        fi
    done
done
# A subparser of a module that does parse still reads its text in a file that doesn't, in a build and in the editor: both errors show.
printf 'name = "t"\nentry = "half.ab"\n' > "$p/abla.toml"
printf '%s\n' 'import "abla/json"' 'fun data(): Json = $json {"a": 1 "b": 2}' 'fun half(x: int): int = x +' 'fun main: int = 0' > "$p/half.ab"
status=0
"$compiler" --emit-llvm "$p/half.ab" > /dev/null 2> "$p/half.build" || status=$?
(( status != 0 )) || fail "a half-typed file built"
(cd "$p" && printf '%s\n' "{\"schema\":1,\"id\":1,\"method\":\"initialize\",\"params\":{\"workspaceRoots\":[\"$p\"],\"clientName\":\"t\",\"clientVersion\":\"1\",\"analysisMode\":\"graph-v2\"}}" \
    '{"schema":1,"id":2,"method":"analyze","params":{}}' '{"schema":1,"id":3,"method":"shutdown","params":{}}' |
    timeout 60 "$compiler" analyze --stdio > half.service 2> half.service.err) || fail "the editor service did not answer"
for answer in build service; do
    for code in E_PARSE_EXPRESSION E_SUBPARSER_FAILURE; do
        grep -q "error\[$code\]" "$p/half.$answer" || { cat "$p/half.$answer" >&2; fail "a half-typed file: no $code ($answer)"; }
    done
done
echo "staged after refusal: a refused graph runs no handler or transform of the program's own; the controls' run; a file that doesn't parse runs none of its own, and intact subparsers still report in it"
