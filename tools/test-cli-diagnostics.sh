#!/usr/bin/env bash
set -euo pipefail
cc=${1:-build/ablac}
[[ $cc == /* ]] || cc=$PWD/$cc
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/cli-hints.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
refuse() {
    cat >main.ab
    if "$cc" --emit-llvm main.ab >out 2>err; then echo "accepted $1"; exit 1; fi
    grep -F "$1" err >/dev/null || { cat err; exit 1; }
    [[ $(grep -c '^error' err) == "${2:-1}" ]] || { cat err; exit 1; }
}
for type in Path AnchoredPath; do
    refuse 'Use `readTextResult()`' <<AB
import "abla/fs"
fun read(p: $type): string = p.readText() ?? "default"
fun main {}
AB
done
refuse 'Remove `??`' <<'AB'
class Path { fun readText(): string = "" }
fun main { val v = Path().readText() ?? "default" }
AB
refuse 'pass `processArguments()`' <<'AB'
import "abla/args"
fun main { val parsed = Cli("tool", "summary").parse() }
AB
refuse 'expects one argument' <<'AB'
class Cli { fun parse(n: int): int = n }
fun main { val v = Cli().parse() }
AB
! grep -F 'processArguments' err || exit 1
refuse 'Use `processEnvironmentOr`' <<'AB'
import "abla/process/environment"
import "abla/io"
fun main { println(processEnvironment("USER")) }
AB
refuse 'but this value is' <<'AB'
import "abla/io"
fun processEnvironment(key: string): string? = null
fun main { println(processEnvironment("USER")) }
AB
! grep -F 'processEnvironmentOr' err || exit 1
refuse E_PARSE_DEFER_BODY <<'AB'
fun main { defer cleanup() }
AB
refuse E_PARSE_DEFER_BODY 2 <<'AB'
fun main {
    defer cleanup()
    val missing =
}
AB
grep -F 'E_PARSE_EXPRESSION' err >/dev/null || { cat err; exit 1; }
refuse 'takes one byte limit and blocks' <<'AB'
import "abla/io/lines"
fun main {
    var input = stdinLines()
    val result = input.readLine(timeoutMilliseconds = 50, maximumBytes = 512)
}
AB
refuse 'E_NAMED_ARGUMENT_TARGET' <<'AB'
import "abla/io/lines"
fun main {
    var input = stdinLines()
    val result = input.readLine(timeoutMilliseconds = 50)
}
AB
