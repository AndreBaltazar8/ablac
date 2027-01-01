#!/usr/bin/env bash
# The x86-64 Linux release backend aligns the closing-quote scan. Inspect
# linked code, since inlining and splitting both change the final offsets.
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS
export ABLA_DEBUG=0
if [[ $(uname -sm) != "Linux x86_64" ]]; then
    echo "JSON scan alignment applies only to Linux x86-64 release builds"
    exit 0
fi
compiler=${1:-build/ablac}
out=build/json-scan-line
mkdir -p "$out"
cat >"$out/tiny.ab" <<'AB'
import "abla/json"
import "abla/process/arguments"
import "abla/io"
fun main {
    val reader = jsonObjectReader(processArgument(0))
    println(reader.next())
    println(reader.readString())
}
AB
cat >"$out/server.ab" <<'AB'
import "abla/json"
import "abla/http"
import "abla/http/event"
import "abla/sys/linux/net"
fun echo(request: HttpRequest): HttpResponse {
    val reader = jsonObjectReader(request.body)
    val key = reader.next()
    return httpText(key + reader.readString())
}
fun main: int = httpEventServerHandler(echo, ipv4Loopback(8000)).run()
AB

for name in tiny server; do
    "$compiler" build --no-cache "$out/$name.ab" -o "$out/$name"
    llvm-objdump -d --no-show-raw-insn "$out/$name" >"$out/$name.s"
    node - "$out/$name.s" <<'JS'
const file = process.argv[2]
const asm = require('fs').readFileSync(file, 'utf8')
// Stable Abla symbol for jsonParseStringFallback, optionally split into a unit.
const symbol = /^\w+ <(?:__abla_unit\.)?abla_fn_203639622_968707960_direct>:\n((?:[ \t]+[^\n]*\n)+)/m.exec(asm)
if (!symbol) throw Error(file + ': missing jsonParseStringFallback')
const ins = [...symbol[1].matchAll(/^\s*([\da-f]+):\s+(.*)$/gm)]
const addr = i => parseInt(ins[i][1], 16)
let scans = 0
for (let i = 0; i + 1 < ins.length; ++i) {
    const jump = /^jne\s+0x([\da-f]+)/.exec(ins[i][2])
    if (!jump) continue
    const start = parseInt(jump[1], 16)
    const first = ins.findIndex((_, j) => addr(j) === start)
    if (first < 0 || first >= i) continue
    // The byte loop steps over backslashes and stops at a double quote.
    const body = ins.slice(first, i).map(x => x[2]).join('\n')
    if (!/cmp\w*\s+\$(0x5c|92),/.test(body) || !/cmp\w*\s+\$(0x22|34),/.test(body)) continue
    const end = addr(i + 1) - 1
    if (Math.floor(start / 64) !== Math.floor(end / 64))
        throw Error(file + ': quote scan crosses a line at ' + start.toString(16) + '..' + end.toString(16))
    ++scans
}
if (scans !== 1) throw Error(file + ': expected one quote scan, found ' + scans)
console.log(file + ': quote scan fits one cache line')
JS
done
