// Keep the advice executable. Check the original detail and location in legacy mode too.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const compiler = resolve(process.argv[2] || 'build/ablac')
const directory = name => resolve('build/go-ports', name)
function compile(name, text, status = 0, legacy = false) {
  const cwd = directory(name)
  mkdirSync(cwd, { recursive: true })
  writeFileSync(resolve(cwd, name + '.ab'), text + '\n')
  const args = ['--emit-llvm', name + '.ab']
  if (legacy) args.unshift('--diagnostic-format=legacy')
  const run = spawnSync(compiler, args, { cwd, encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] })
  assert.equal(run.status, status, name + '\n' + run.stderr)
  return run.stderr
}

function refused(name, text, code, advice, count = 1) {
  const legacy = compile(name, text, 1, true)
  const log = compile(name, text, 1)
  const range = s => s.match(/^source\[\w+\]:.*?:(\d+):(\d+)/m).slice(1).map(Number)
  assert.ok(legacy.includes(code) && !legacy.includes(advice), legacy)
  assert.deepEqual(range(log), range(legacy))
  assert.equal(log.match(/^error\[/gm)?.length, count, log)
  assert.ok(log.includes(advice), log)
  const ds = analyze(name, text)
  const d = ds.find(d => d.message.includes(code))
  assert.ok(d && JSON.stringify(d.display).includes(advice), JSON.stringify(ds))
  const [start, end] = range(legacy)
  // Analyze expands call targets and unknown methods to the full written name.
  const written = code.startsWith('call.target:') ? code.split(':')[1]
    : code === 'method.unknown:' ? text.slice(start).match(/^\w+/)[0] : ''
  assert.deepEqual(d.range, { start, end: written ? start + written.length : end })
  assert.equal(ds.filter(d => d.message.startsWith('error[')).length, count)
  return log
}

function analyze(name, text) {
  return snapshots(name, [text])[0]
}
function snapshots(name, texts) {
  const cwd = directory(name)
  const path = resolve(cwd, name + '.ab')
  const uri = pathToFileURL(path).href
  const input = [
    ['initialize', { workspaceRoots: [cwd], clientName: 'ports', clientVersion: '1', analysisMode: 'graph-v2' }],
    ...texts.flatMap((text, i) => [
      [i ? 'document/change' : 'document/open', { uri, text: text + '\n', version: i + 1 }],
      ['analyze', { roots: [path], fields: ['diagnostics'] }]
    ])
  ].map(([method, params], i) => JSON.stringify({ schema: 1, id: i + 1, method, params })).join('\n') + '\n'
  const r = spawnSync(compiler, ['analyze', '--stdio'], { input, cwd, encoding: 'utf8', maxBuffer: 16 << 20 })
  assert.ifError(r.error)
  assert.equal(r.status, 0, r.stderr)
  const replies = r.stdout.trim().split('\n').map(line => JSON.parse(line))
  return texts.map((_, i) => replies[2 + 2 * i].result.documents.find(d => d.uri === uri).diagnostics)
}
refused('go', 'fun produce() = 1\nfun main { go produce() }', 'E_PARSE_STATEMENT_SEPARATOR', 'await worker')
compile('go-name', 'fun go() = 1\nfun main { val worker = thread { go() }\n await worker }')

for (const [ctor, advice] of [['WaitGroup()', 'move(workers)'], ['Channel<int>(2)', 'bounded queue']]) {
  const name = ctor.split(/[<(]/)[0]
  refused(name, 'fun main {\n val wg = ' + ctor + '\n val t = thread { wg.done() }\n await t\n}',
    'call.target:' + ctor.split('(')[0], advice)
}
compile('own', 'class WaitGroup()\nclass Channel<T>(val x: T)\nfun main { val w = WaitGroup()\n val c = Channel<int>(1) }')

const captures = 'fun main {\n var input = 1\n var n = 2\n val t = thread { n + input }\n await t\n}'
const notes = refused('captures', captures, 'thread.capture-type:n:', 'declare `n` with `by TVar(...)`', 2)
for (const word of ['n', 'input']) {
  const pos = captures.indexOf(word, captures.indexOf('n + input'))
  assert.ok(notes.includes('source[related]:captures.ab:' + pos + ':' + (pos + word.length)), notes)
}
compile('captures-fixed', captures.replace(/var/g, 'val'))

const workers = 'fun main {\n val workers: array<Thread<int>> = []\n workers.append(thread { 1 })\n '
refused('index', workers + 'val joined = await workers[0]\n}', 'ownership.await-borrow:workers', 'workers.takeAt(i)')
refused('loop', workers + 'for (worker in workers) { await worker }\n}', 'ownership.await-borrow:worker', 'in move(workers)')
compile('join', workers + 'for (worker in move(workers)) { await worker }\n}')
compile('one', workers + 'val worker = workers.takeAt(0)\n await worker\n}')

for (const op of ['getValue()', 'setValue(1)']) {
  const name = op.split('(')[0]
  refused(name, 'fun main {\n val slot = TVar(0)\n slot.' + op + '\n}',
    'stm.outside-atomic:' + name, 'atomic { slot.' + name)
}

for (const op of ['timeout(10)', 'cancel()']) {
  refused('thread-' + op.split('(')[0], 'fun main {\n val worker = thread { 1 }\n worker.' + op + '\n await worker\n}',
    'method.unknown:', 'shared stop flag')
}
refused('selection', 'fun main {\n select {\n case n = <-jobs: return\n }\n}', 'E_PARSE_STATEMENT_SEPARATOR', 'tagged messages to one shared')

const net = 'import "abla/net"\nfun main {\n val server = tcpListenAddress(ipv4Loopback(0))\n '
refused('dial', net + 'tcpConnectAddress(ipv4Loopback(1), 5000)\n}', 'call.target:tcpConnectAddress', 'tcpConnect(ipv4Loopback')
for (const op of ['shutdown()', 'acceptWithTimeout(50)'])
  refused(op.split('(')[0], net + 'server.' + op + '\n}', 'method.unknown:', 'await the workers')

refused('receive', 'fun main {\n val next = <-incoming\n}', 'E_PARSE_EXPRESSION', 'jobs.receive()')
refused('send', 'fun main {\n val incoming = TVar(0)\n incoming <- 42\n}', 'comparison.type:', 'jobs.send(42)')
const channel = 'import "abla/channel"\nfun main {\n val jobs = Channel<int>(1)\n '
const send = refused('channel-send', channel + 'jobs <- 42\n}', 'comparison.type:', 'jobs.send(42)')
assert.match(send, /negative value.*import "abla\/channel"/)
compile('channel-repair', channel + 'jobs.send(42)\n val next = jobs.receive()\n}')
const start = 'var slot: int by TVar(0)\nfun main {\n '
for (const [name, body, count] of [
  ['tail', 'atomic { slot <- 42 }', 1],
  ['middle', 'atomic { slot <- 42; true }', 1],
  ['in-loop', 'for (i in 0 until 1) { atomic { slot <- 42 } }', 1],
  ['conditional', 'if (true) { atomic { slot <- 42 } }', 1],
  ['used', 'val used = atomic { slot <- 42 }', 0],
  ['minus', 'atomic { slot < -1 }', 0],
  ['compact', 'atomic { slot<-1 }', 0]
]) {
  const log = compile(name, start + body + '\n return\n}')
  assert.equal(log.match(/warning\[W_DISCARDED_COMPARISON\]/g)?.length ?? 0, count, log)
  if (count) {
    assert.match(log, /negative value/)
    assert.match(log, /delegated TVar.*jobs\.send\(42\)/)
  }
  const ds = analyze(name, start + body + '\n return\n}')
  assert.equal(ds.filter(d => d.code === 'W_DISCARDED_COMPARISON').length, count, JSON.stringify(ds))
}

// Same bytes in length, same operators, only whitespace moves. Leave disk unchanged.
const arrow = start + 'atomic { slot <- 42 }\n return\n}'
const ordinary = arrow.replace('<- ', '< -')
const counts = snapshots('tail', [ordinary, arrow, ordinary, arrow]).map(ds =>
  ds.filter(d => d.code === 'W_DISCARDED_COMPARISON').length)
assert.deepEqual(counts, [0, 1, 0, 1])

// Compile-time syntax sees less-than, including when rebuilding the expression.
const quote = directory('syntax')
mkdirSync(quote, { recursive: true })
writeFileSync(resolve(quote, 'main.ab'), `import "abla/io"
import "abla/compiler"
import "abla/compiler/parser"
import "abla/order"

compile fun readOp(cursor: ParserCursor): SyntaxExpression {
    parserExpect(cursor, "(")
    val e = parserParseAblaExpression(cursor)
    parserExpect(cursor, ")")
    syntaxString(syntaxText(e))
}
#compilerRegisterSubparser("readOp", readOp)

compile fun rebuild(cursor: ParserCursor): SyntaxExpression {
    parserExpect(cursor, "(")
    val e = parserParseAblaExpression(cursor)
    parserExpect(cursor, ")")
    syntaxBinary(syntaxText(e), syntaxChild(e, 0), syntaxChild(e, 1))
}
#compilerRegisterSubparser("rebuild", rebuild)

class N(val i: int) : Comparable<N> {
    fun compareTo(other: N): int = this.i - other.i
}
operator fun N.unaryMinus(): N = N(-this.i)

compile fun folded(a: int): bool = a <- 1

fun main {
    val a = -2
    val b = N(-2)
    val c = N(1)
    println($readOp(a <- 1))
    val again = $rebuild(a <- 1)
    val value = #folded(-2)
    val ordered = b <- c
    println("$again $value $ordered")
}
`)
const quoted = spawnSync(compiler, ['run', '--built', 'main.ab'], { cwd: quote, encoding: 'utf8' })
assert.equal(quoted.status, 0, quoted.stderr)
assert.equal(quoted.stdout, '<\ntrue true true\n')
