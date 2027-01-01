#!/usr/bin/env bash
# `when { a > b -> x  else -> y }`. The accepted forms run in tests/cases/modules/when-conditions.ab (interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt). Here: one error for each mistake, which names `when`, and the editor keeps its hands off the arms.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
work="$project_root/build/when-conditions"
rm -rf "$work"; mkdir -p "$work"; cd "$work"
fail() { echo "when-conditions: $1" >&2; cat log >&2; exit 1; }
# refuse SOURCE ERRORS TEXT...: the program has that many errors, and the output has each text.
refuse() {
    printf '%s\nfun main { }\n' "$1" > main.ab
    if "$compiler" check main.ab > log 2>&1; then fail "accepted: $1"; fi
    [[ $(grep -c '^error' log) == "$2" ]] || fail "expected $2 error(s): $1"
    shift 2
    for text in "$@"; do grep -F -- "$text" log > /dev/null || fail "missing: $text"; done
}
refuse 'fun f(n: any): int = when { is string -> 1; else -> 2 }' 1 'E_PARSE_WHEN_SUBJECT' '`shape is string -> …`'
refuse 'fun f(n: any): int = when { is string, is int -> 1; else -> 2 }' 1 'E_PARSE_WHEN_SUBJECT'
refuse 'fun f(n: int): int = when { n > 1, n < 0 -> 1; else -> 2 }' 1 'E_PARSE_WHEN_COMMA' 'Join the conditions with `||`'
refuse 'fun f(n: int): int = when { else -> 1; n > 1 -> 2; n > 2 -> 3 }' 1 'E_PARSE_WHEN_ELSE' 'Move `else` to the end'
refuse 'fun f(n: int): int = when { }' 1 'E_PARSE_WHEN_ARMS'
refuse 'fun f(n: int): int = when { n > 1 => 1; else => 2 }' 1 'A `when` arm uses `->`.'
refuse 'fun f(n: int): int = when { n -> 1; else -> 2 }' 1 'A `when` condition must be `bool`, but this one is `int`.'
refuse 'fun f(n: int): string = when { n > 1 -> "x" }' 1 'this `when` gives no `string` when none of its conditions holds'
refuse 'fun f(n: int): int = when { n > 1 -> 1; n > 0 -> "x"; else -> 2 }' 1 'every arm of this `when` must give `int`'
# The hint that turns an `if` ladder into `when (n)` rewrites source text, so it must not touch arms.
printf 'fun f(n: int): int = when {\n    n == 1 -> 10\n    n == 2 -> 20\n    n == 3 -> 30\n    else -> 0\n}\nfun main { f(1) }\n' > main.ab
"$compiler" fix main.ab > log 2>&1 || true
! grep -F 'when (n)' log > /dev/null || fail 'the ladder rewrite was offered for the arms of a `when`'
# A name alone before `->` is a condition, not a lambda parameter: each file reads its own private `ready`.
printf 'private val ready = true\nfun library(): string = when { ready -> "yes" else -> "no" }\n' > library.ab
printf 'import "abla/io"\nimport "library.ab"\nprivate val ready = false\nfun main { println("${library()} ${when { ready -> "yes" else -> "no" }}") }\n' > main.ab
"$compiler" build --fast main.ab -o main > log 2>&1 || fail 'two private names did not build'
[[ $(./main) == 'yes no' ]] || fail "two private names printed $(./main)"
# As long as an else-if chain may be, and one clear error past it.
arms() { echo 'fun f(n: int): int = when {'; for ((i = 0; i < $1; i++)); do echo "    n == $i -> $i"; done; printf '    else -> -1\n}\nfun main { f(1) }\n'; }
arms 2400 > main.ab; "$compiler" check main.ab > log 2>&1 || fail '2400 arms'
arms 2600 > main.ab; if "$compiler" check main.ab > log 2>&1; then fail '2600 arms accepted'; fi
grep -F 'E_PARSE_NESTING' log > /dev/null || fail 'no nesting error'
echo 'when conditions: ok'
