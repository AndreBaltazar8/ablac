#!/usr/bin/env bash
# The x86-64 Linux release backend aligns the loop that decodes a JSON string
# with escapes, so that its code for a plain byte sits in one cache line. Inspect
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
// Stable Abla symbols for jsonParseEscapedNative and its caller jsonParseStringFallback, which it can be
// inlined into, optionally split into a unit.
let loops = 0
for (const name of ['121549006_710262953', '203639622_968707960']) {
    const symbol = new RegExp('^\\w+ <(?:__abla_unit\\.)?abla_fn_' + name + '_direct>:\\n((?:[ \\t]+[^\\n]*\\n)+)', 'm').exec(asm)
    if (!symbol) continue
    const ins = [...symbol[1].matchAll(/^\s*([\da-f]+):\s+(.*)$/gm)]
    const addr = i => parseInt(ins[i][1], 16)
    const headers = new Set()
    ins.forEach((x, i) => {
        const jump = /^j\w+\s+0x([\da-f]+)/.exec(x[2])
        if (jump && parseInt(jump[1], 16) < addr(i)) headers.add(parseInt(jump[1], 16))
    })
    for (const start of headers) {
        // From the loop's first instruction to the jump after the store: a load, the tests for a
        // backslash, a quote and a control byte, and the store.
        const first = ins.findIndex((_, j) => addr(j) === start)
        let last = first
        while (last + 1 < ins.length && !/^(jmp|ret|call)/.test(ins[last][2])) ++last
        const body = ins.slice(first, last + 1).map(x => x[2]).join('\n')
        if (!/cmp\w*\s+\$(0x5c|92),/.test(body) || !/cmp\w*\s+\$(0x22|34),/.test(body) || !/movb\s+%\w+, \(/.test(body)) continue
        const end = addr(last + 1) - 1
        // The code before this loop, in the one around it, runs on into it.
        if ([...headers].some(h => h > start && h <= end)) continue
        if (Math.floor(start / 64) !== Math.floor(end / 64))
            throw Error(file + ': plain byte path crosses a line at ' + start.toString(16) + '..' + end.toString(16))
        ++loops
    }
}
if (loops !== 1) throw Error(file + ': expected one decode loop, found ' + loops)
console.log(file + ': the plain byte path of the decode loop fits one cache line')
JS
done
