#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

reject() {
    cat >"$tmp/main.ab"
    status=0
    "$compiler" --emit-llvm "$tmp/main.ab" >/dev/null 2>"$tmp/errors" || status=$?
    if [[ $status != 1 || $(grep -c '^error\[' "$tmp/errors") != "$1" ]]; then
        cat "$tmp/errors" >&2
        exit 1
    fi
}
has() { grep -F -- "$1" "$tmp/errors" >/dev/null || { cat "$tmp/errors" >&2; exit 1; }; }
accept() {
    cat >"$tmp/main.ab"
    "$compiler" --emit-llvm "$tmp/main.ab" >/dev/null
}

reject 1 <<'AB'
import "abla/bytes"
fun main { val b = byteBuffer(); b.appendByte(255) }
AB
has 'Use `appendByteValue(value)`'
accept <<'AB'
import "abla/bytes"
fun main { val b = byteBuffer(); b.appendByteValue(255) }
AB
reject 1 <<'AB'
class ByteBuffer { fun appendByte(value: string) {} }
fun main { ByteBuffer().appendByte(255) }
AB
has 'to make text of it'
reject 1 <<'AB'
import "abla/yaml"
fun numeric(x: Yaml): bool = x.isNumber
fun main {}
AB
has 'Use `.isNumber()`'
reject 1 <<'AB'
import "abla/yaml"
fun count(x: Yaml): int = x.keys().size
fun main {}
AB
has 'Use `.keys`'
accept <<'AB'
import "abla/yaml"
fun numeric(x: Yaml): bool = x.isNumber()
fun count(x: Yaml): int = x.keys.size
fun main {}
AB
reject 1 <<'AB'
class Counter { fun plus(n: int): int = n }
fun main { val n = Counter().plus }
AB
if grep -F 'Use `.plus()`' "$tmp/errors"; then exit 1; fi
reject 1 <<'AB'
class Change(apply: bool)
fun enabled(c: Change): int = if (c.apply) 1 else 0
fun main {}
AB
has 'val apply: bool'
accept <<'AB'
class Change(val apply: bool)
fun enabled(c: Change): int = if (c.apply) 1 else 0
fun main {}
AB
reject 1 <<'AB'
import "abla/bytes"
fun add(b: ByteBuffer) { b.appendText("ok") }
fun main {}
AB
has 'var b: ByteBuffer'
accept <<'AB'
import "abla/bytes"
fun add(var b: ByteBuffer) { b.appendText("ok") }
fun main { val b = byteBuffer()
    add(b) }
AB
reject 1 <<'AB'
import "abla/yaml"
fun main { val l = YamlLimits(maxBytes = 512) }
AB
has 'Available parameters include'
has '`maximumBytes`'
reject 1 <<'AB'
import "abla/yaml"
fun main { val l = yamlDefaultLimits().copy(maxBytes = 512) }
AB
has '`YamlLimits` has no field called `maxBytes`'
has '`maximumBytes`'
accept <<'AB'
import "abla/yaml"
fun main { val l = YamlLimits(maximumBytes = 512) }
AB
reject 1 <<'AB'
import "abla/process"
fun main: int = command("true").run(timeoutMilliseconds = 1)
AB
has 'E_NAMED_ARGUMENT_TARGET'
