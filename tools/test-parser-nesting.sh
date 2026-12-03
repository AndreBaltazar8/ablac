#!/usr/bin/env bash
# The parser is recursive: a file of thousands of open parentheses, nested blocks or `else if` links used to end the compiler with "panic: stack overflow",
# and an editor's analysis service with it (#1139 programme, hostile project opened in an editor). Past 1000 levels of nesting or 2500 links of an else-if
# chain the parser now reports one E_PARSE_NESTING error and stops (it was 503 errors once, one per enclosing block); the depths real code uses (here 900 parentheses,
# 800 nested blocks and a 2000-link chain) are analyzed in one service session.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
t=$(mktemp -d "$project_root/build/parser-nesting.XXXXXX")
trap 'rm -rf -- "$t"' EXIT
export ABLA_SYSROOT=$project_root
failures=0
fail() { printf 'parser nesting: %s\n' "$1" >&2; failures=$((failures + 1)); }
rep() { local i; for ((i = 0; i < $2; i++)); do printf "$1"; done; }
project() { mkdir -p "$t/$1"; printf 'name = "t"\nentry = "main.ab"\n' > "$t/$1/abla.toml"; cat > "$t/$1/main.ab"; }
chain() { printf 'fun f(x: int): int {\n    if (x == 0) 0\n'; local i; for ((i = 1; i <= $1; i++)); do printf '    else if (x == %s) %s\n' "$i" "$i"; done; printf '    else -1\n}\n'; }
parens() { printf 'fun g: int = '; rep '(' "$1"; printf 1; rep ')' "$1"; echo; }
blocks() { printf 'fun h: int {\n'; rep 'if (true) {\n' "$1"; printf '1\n'; rep '}\n' "$1"; printf '0\n}\n'; }
# The shape of tools/test-nested-block-types.sh: each block a local and an `if` whose branch is the next block, `else aN` after it.
nested() { printf 'fun %s(x: int): int {\n' "$1"; local l; for ((l = 0; l < $2; l++)); do printf 'val a%s = x + %s\nif (a%s > %s) {\n' "$l" "$l" "$l" "$l"; done; printf 'x\n'; for ((l = $2 - 1; l >= 0; l--)); do printf '} else a%s\n' "$l"; done; printf '}\n'; }
# A chain of N prefix operators (`- - - 1`; it once took over a minute at 17000, each one a level of the lowering).
prefixes() { printf 'fun p: int = '; rep ' -' "$1"; echo ' 1'; }
# A chain of N calls on one value, and a string interpolation nested N deep (each level once made the lexer scan the rest of the source again).
calls() { printf 'class C() { fun a(): C = this }\nfun k: int {\n    val c = C()\n    c'; rep '.a()' "$1"; printf '\n    return 0\n}\n'; }
interpolations() { printf 'fun s: int {\n    val v = '; rep '"${' "$1"; printf 1; rep '}"' "$1"; printf '\n    return v.size\n}\n'; }
# One expression of N binary operators (OPERATOR then the operand, as `+ 1`), and of N `??`: a loop for the parser (`??` a recursion), but a tree as
# deep as the chain for the passes after it (200000 `+` overflowed the stack; 50000 `<<` took 31 s). In a `#` function too.
operators() { printf 'fun %s: int {\n    val y = 1' "$1"; rep "$2" "$3"; printf '\n    return if (y > 0) 0 else 1\n}\n'; }
nulls() { printf 'fun nd(n: int?): int {\n    return n'; rep ' ?? n' "$1"; printf ' ?? 0\n}\n'; }
compileOperators() { printf 'compile fun ct(): int = 1'; rep ' + 1' "$1"; printf '\nval ctValue = #ct()\n'; }
service() { # service NAME: initialize, analyze, shutdown; the replies are in service.json
    printf '%s\n%s\n%s\n' "{\"schema\":1,\"id\":1,\"method\":\"initialize\",\"params\":{\"workspaceRoots\":[\"$t/$1\"],\"clientName\":\"t\",\"clientVersion\":\"1\",\"analysisMode\":\"graph-v2\"}}" '{"schema":1,"id":2,"method":"analyze","params":{}}' '{"schema":1,"id":3,"method":"shutdown","params":{}}' |
        (cd "$t/$1" && timeout 120 "$compiler" analyze --stdio > service.json 2> service.err) || true
    [ "$(wc -l < "$t/$1/service.json")" = 3 ]
}
refused() { # refused NAME: the build says E_PARSE_NESTING, without crashing
    local status=0; (cd "$t/$1" && timeout -k 5 120 "$compiler" build --project . -o out --fast --no-cache > build.log 2>&1) || status=$?
    [[ $status != 124 && $status != 137 ]] || { fail "$1: no answer in 120 s"; return; }
    [[ $status != 0 ]] || { fail "$1: built"; return; }
    grep 'E_PARSE_NESTING' "$t/$1/build.log" > /dev/null || fail "$1: no E_PARSE_NESTING: $(head -c 150 "$t/$1/build.log" | tr '\n' ' ')"
    # The only error: the parser ends the file, and the blocks it was inside do not each report that they did not end.
    errors=$(grep -c '^error\[' "$t/$1/build.log" || true)
    [[ $errors == 1 ]] || fail "$1: $errors errors reported, not the one E_PARSE_NESTING"
}

# What real code nests, all in one file: 900 parentheses, 800 nested blocks of the shape test-nested-block-types builds, a 2000-link else-if chain, a chain of 1000 calls, 300 nested interpolations, 900 prefix operators, 9000 `+` and 2000 `??` in one expression, analyzed with no nesting error in one session.
{ parens 900; nested under 800; chain 2000; calls 1000; interpolations 300; prefixes 900; operators sums ' + 1' 9000; nulls 2000; echo 'fun main: int = 0'; } | project under
service under || fail "under: the analysis service did not answer"
if grep 'E_PARSE_NESTING\|NESTING' "$t/under/service.json" > /dev/null; then fail "under: depths below the limits were refused"; fi
# Just over each limit (2400 levels, each expression and each block one; 2500 links), one file per construct, and the extreme that used to overflow the stack.
{ parens 2600; echo 'fun main: int = 0'; } | project over-parens
{ nested over 1300; echo 'fun main: int = 0'; } | project over-blocks
{ chain 2600; echo 'fun main: int = 0'; } | project over-chain
{ calls 2600; echo 'fun main: int = 0'; } | project over-calls
{ interpolations 1300; echo 'fun main: int = 0'; } | project over-interpolations
{ interpolations 60000; echo 'fun main: int = 0'; } | project extreme-interpolations
{ calls 60000; echo 'fun main: int = 0'; } | project extreme-calls
{ prefixes 2600; echo 'fun main: int = 0'; } | project over-prefixes
{ prefixes 60000; echo 'fun main: int = 0'; } | project extreme-prefixes
{ parens 100000; echo 'fun main: int = 0'; } | project extreme
# 10000 operators in one expression (outside its parentheses, arguments and blocks) are the most; one more is refused.
{ operators sums ' + 1' 10001; echo 'fun main: int = 0'; } | project over-operators
{ operators shifts ' << 0' 10001; echo 'fun main: int = 0'; } | project over-shifts
{ nulls 10001; echo 'fun main: int = 0'; } | project over-nulls
{ operators sums ' + 1' 200000; echo 'fun main: int = 0'; } | project extreme-operators
{ compileOperators 100000; echo 'fun main: int = 0'; } | project extreme-compile-operators
refused over-operators
refused over-shifts
refused over-nulls
refused extreme-operators
refused extreme-compile-operators
refused over-parens
refused over-blocks
refused over-chain
refused extreme
refused over-calls
refused over-interpolations
refused extreme-interpolations
refused extreme-calls
refused over-prefixes
refused extreme-prefixes
service extreme || fail "extreme: the analysis service did not answer"
# A chain of 1000 `??` builds: lowering typed each link's `absent` (the rest of the chain) twice, and scanned every refinement for each
# name, so 14 links took over 30 s and 1000 never ended. About 2 s now; 60 s here.
{ nulls 1000; echo 'fun main: int = nd(1)'; } | project null-chain
status=0; (cd "$t/null-chain" && timeout -k 5 60 "$compiler" build --project . -o out --fast --no-cache > build.log 2>&1) || status=$?
[[ $status == 0 ]] || fail "null-chain: a chain of 1000 ?? did not build in 60 s (status $status): $(head -c 150 "$t/null-chain/build.log")"
# Its lowering still grows with the square of the chain, as an else-if chain's does, and takes the same limit: 2500 links build in 60 s,
# 2501 are one E_PARSE_NESTING (nulls N writes N links and a last `?? 0`).
{ nulls 2499; echo 'fun main: int = nd(1)'; } | project longest-null-chain
status=0; (cd "$t/longest-null-chain" && timeout -k 5 60 "$compiler" build --project . -o out --fast --no-cache > build.log 2>&1) || status=$?
[[ $status == 0 ]] || fail "longest-null-chain: a chain of 2500 ?? did not build in 60 s (status $status): $(head -c 150 "$t/longest-null-chain/build.log")"
{ nulls 2500; echo 'fun main: int = 0'; } | project over-null-chain
refused over-null-chain
grep 'an else-if or `??` chain of more than 2500 links' "$t/over-null-chain/build.log" > /dev/null || fail "over-null-chain: not refused as a chain of more than 2500"
# The links of the right side count through parentheses too: 2501 `??`, every tenth opening one more level of parentheses (250, under
# the nesting limit), are refused as a chain, not built.
{ printf 'fun nd(n: int?): int {\n    return n'; for ((i = 1; i <= 2500; i++)); do if ((i % 10 == 0)); then printf ' ?? (n'; else printf ' ?? n'; fi; done; printf ' ?? 0'; rep ')' 250; printf '\n}\nfun main: int = 0\n'; } | project over-null-chain-parenthesized
refused over-null-chain-parenthesized
grep 'an else-if or `??` chain of more than 2500 links' "$t/over-null-chain-parenthesized/build.log" > /dev/null ||
    fail "over-null-chain-parenthesized: not refused as a chain of more than 2500"

[ "$failures" = 0 ] || { printf 'parser nesting: %d failure(s)\n' "$failures" >&2; exit 1; }
echo "parser nesting: deep nesting and long else-if chains are one E_PARSE_NESTING error, not a stack overflow; the service answers; a chain of 1000 or 2500 ?? builds, and 2501 are refused"
