// Keep the advice executable. Check the original detail and location in legacy mode too.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const compiler = resolve(process.argv[2] || 'build/ablac')
const cwd = resolve('build/worker-diagnostics')
mkdirSync(cwd, { recursive: true })
function compile(name, text, status = 0, legacy = false) {
  writeFileSync(resolve(cwd, name + '.ab'), text + '\n')
  const args = ['--emit-llvm', name + '.ab']
  if (legacy) args.unshift('--diagnostic-format=legacy')
  const run = spawnSync(compiler, args, { cwd, encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] })
  assert.equal(run.status, status, name + '\n' + run.stderr)
  return run.stderr
}
function refused(name, text, code, sentence, count = 1) {
  const legacy = compile(name, text, 1, true)
  const log = compile(name, text, 1)
  assert.ok(legacy.includes(code), legacy)
  assert.ok(log.includes(code), log)
  assert.equal(log.match(/--> .*/)?.[0], legacy.match(/--> .*/)?.[0], log)
  assert.equal(log.match(/^error\[/gm)?.length, count, log)
  assert.ok(log.includes(sentence), log)
  return log
}

for (const [name, type, value] of [
  ['map', 'Map<string, int>', 'Map<string, int>()'],
  ['array', 'array<int>', '[1]'],
  ['object', 'Cache', 'Cache(2)']
]) {
  const prefix = 'class Cache(val size: int)\n'
  const wrapper = 'resource class Box(val data: ' + type + ')'
  refused(name, prefix + 'fun main { val m = Mutex(' + value + ') }', 'mutex.element-affine:', wrapper)
  compile(name + '-fixed', prefix + wrapper + '\nfun main { val m = Mutex(Box(' + value + ')) }')
}

refused('mutex-number', 'fun main { val hits = Mutex(0) }', 'mutex.element-affine:i64', 'val hits = TVar(0)')
compile('mutex-number-fixed', 'fun main { val hits = TVar(0)\n val job = thread { atomic { hits.setValue(hits.getValue() + 1) } }\n await job }')
refused('shared-number', 'fun main { val n = Shared(1) }', 'shared.element-affine:i64', 'local `val` of type `int`')
compile('shared-number-fixed', 'fun main { val n = 1\n val job = thread { n }\n val answer = await job }')
refused('shared-list', 'fun main { val a = Shared(["Ada"]) }', 'shared.element-affine:array:string',
  'resource class Box(val data: array<string>)')
compile('shared-list-fixed', 'resource class Box(val data: array<string>)\nfun main { val a = Shared(Box(["Ada"])) }')
const locked = 'resource class Count(var n: int)\nresource class Other(var n: int)\nfun main { val m = Mutex(Count(0))\n'
refused('callback', locked + 'm.with(42) }', 'mutex.with.callback', 'a callback with one `var` parameter')
refused('reader', locked + 'm.with { c -> c.n } }', 'mutex.with.callback-mode', 'borrow the value held by the mutex')
refused('wrong-payload', locked + 'm.with { var c: Other -> c.n } }', 'mutex.with.callback-type',
  'holds `Count`, but the callback takes `Other`')
compile('reader-fixed', locked + 'm.with { var c -> c.n } }')
const badCounter = refused('bad-counter', 'fun main { val m = Mutex(0)\n m.with { var n -> n += 1 } }',
  'ownership.mutable-borrow-type:lambda', 'cannot be borrowed this way', 3)
assert.doesNotMatch(badCounter, /^error\[E_SEMANTIC\]: (ownership\.|mutex\.)/m)

for (const global of [false, true]) {
  const name = global ? 'global' : 'local'
  const flag = 'var done = false'
  const start = (global ? flag + '\nfun main {' : 'fun main {\n    ' + flag) + '\n    val job = thread { '
  const end = ' }\n    await job\n}'
  const log = refused(name, start + 'done = true' + end,
    global ? 'thread.mutable-global' : 'thread.capture-mutation', 'TVar(false)')
  assert.doesNotMatch(log, /Shared/)
  refused(name + '-read', start + 'done' + end,
    global ? 'thread.mutable-global' : 'thread.capture-type:done:', global ? 'Shared' : 'by TVar')
  compile(name + '-fixed', start.replace(flag, 'var done: bool by TVar(false)') +
    'atomic { done = true }' + end)
}
refused('another-read', 'fun main {\n var done = false\n var x = true\n val t = thread { done = x }\n await t\n}',
  'thread.capture-type:x:bool', 'TVar(false)', 2)

const queue = (type, value, body) => 'class Job(val id: int)\nvar last: ' + type + ' by TVar(' + value + ')\nfun main { atomic {\n' + body
refused('tvar-array', queue('array<int>', '[1]', ' last.size\n} }'), 'stm.value:array<int>', 'resource class behind a `Mutex`')
const store = queue('Job', 'Job(1)', ' val next = Job(2)\n last = next\n')
compile('store', store + '}\n return\n}')

const job = 'fun main {\n val job = task { 1 }\n '
for (const call of ['await job.timeout(50)', 'job.cancel()']) {
  const log = refused(call.includes('50') ? 'timed' : 'cancel', job + call + '\n}',
    'method.unknown:', 'See Cooperative cancellation in the concurrency guide.')
  assert.doesNotMatch(log, /await.type|extension imports/)
}
refused('await-number', 'fun main { val x = await 1 }', 'await.type:i64', 'but this value is `int`')
refused('await-missing', 'fun main { val x = await missing() }', 'call.target:missing', 'missing')
compile('await-fixed', job + 'val x = await job\n}')

const hits = 'import "abla/io"\nvar hits: int by TVar(0)\nfun main { '
refused('read', hits + 'println("hits=$hits") }', 'stm.outside-atomic:hits', 'Read `hits` inside `atomic { hits }`')
refused('write', hits + 'hits = 1 }', 'stm.outside-atomic:hits', 'Write to `hits` inside a transaction')
compile('read-write', hits + 'atomic { hits = 1 }\n println("${atomic { hits }}") }')

const worker = 'fun main {\n val job = thread { 42 }\n '
const join = refused('join', worker + 'val x = job.join(100)\n}', 'method.unknown:thread:i64.join', 'Thread<int>')
assert.match(join, /Use `await`/)
refused('wrong-type', worker + 'val x: string = job\n}', 'local.initializer:x', 'Thread<int>')
for (const kind of ['thread', 'task']) {
  const start = worker.replace('thread', kind) + 'val x = await job\n '
  const twice = refused(kind + '-twice', start + 'val y = await job\n}', 'ownership.use-after-move:', 'Await it once')
  assert.doesNotMatch(twice, /move a copy/)
  compile(kind + '-once', start + 'val y = x\n}')
}

const channel = 'import "abla/channel"\n'
const jobQueue = channel + 'fun main { val q = Channel<int>(1)\n'
const clone = refused('channel-clone', jobQueue + 'val peer = q.clone() }', 'method.unknown:', 'Several threads')
assert.doesNotMatch(clone, /Did you mean `close`/)
compile('channel-reuse', jobQueue + 'val peer = q\nval t = thread { peer.send(3) }\nq.receive()\nawait t }')
// Member lookup uses the single best match, free calls use all nearest names.
const typos = [
  ['clsoe', 'close', true], ['remve', 'remove', true], ['cancell', 'cancel', true],
  ['Clear', 'clear', true], ['clone', 'close', false], ['remote', 'remove', false],
  ['train', 'drain', false], ['rest', 'reset', false], ['remotAt', 'removeAt', false],
  ['delate', 'delete', false], ['shutdo', 'shutdown', false]
]
for (const member of [true, false]) {
  const definitions = [...new Set(typos.map(([, target]) => target))].map(name => 'fun ' + name + '() {}').join('\n')
  const calls = typos.map(([name]) => (member ? 'A().' : '') + name + '()').join('\n')
  const decl = member ? 'class A {\n'+definitions+'\n}' : definitions
  const log = compile('near-' + member, decl+'\nfun main {\n'+calls+'\n}', 1)
  const errors = log.split(/^error\[/m).slice(1)
  assert.equal(errors.length, typos.length, log)
  for (const [i, [name, target, suggest]] of typos.entries()) {
    assert.ok(errors[i].includes(name), errors[i])
    assert.equal(errors[i].includes('Did you mean `'+target+'`?'), suggest, errors[i])
  }
}
for (const handle of ['Mutex','Shared']) {
  const head = 'resource class Box(val n: int)\nfun main { val m = ' + handle + '(Box(1))\n'
  const read = handle === 'Mutex' ? '.with { var b -> b.n }' : '.get().n'
  const body = 'val t = thread { m' + read + ' }\nval a = await t\nval b = m' + read + ' }'
  refused(handle+'-capture', head+body, 'ownership.use-after-move', 'val other = m.clone()')
  compile(handle+'-clone', head+'val other = m.clone()\n'+body.replace('{ m','{ other'))
}
for (const [label, arg, code] of [['named','timeoutMilliseconds = 20','E_NAMED_ARGUMENT_TARGET'],['positional','20','method.arity:']]) {
  const err = refused('deadline-'+label, jobQueue+'q.receive('+arg+') }', code, 'ends the whole stream')
  assert.match(err, /tryReceive/)
}
refused('channels-select', jobQueue+'select(q, Channel<string>(2)) }', 'call.target:select', 'tagged messages')
assert.doesNotMatch(compile('mixed-select', jobQueue+'select(q, 3) }',1), /tagged messages/)
refused('capacity', channel+'fun main { Channel<int>() }', 'E_NAMED_ARGUMENT_REQUIRED', 'at least 1')
refused('send-array', channel+'fun main { Channel<array<int>>(2) }','channel.element:', 'Channel<int>(1)')
refused('send-var', channel+'class Work(var n: int)\nfun main { Channel<Work>(2) }','channel.element:', 'class Work(val n: int)')
compile('send-val', channel+'class Work(val n: int)\nfun main { Channel<Work>(2) }')
assert.doesNotMatch(compile('send-mixed',channel+'class Work(var n: int, val v: array<int>)\nfun main { Channel<Work>(2) }',1), /immutable message/)
const readHead = 'import "abla/io/lines"\nimport "abla/io/lines/signal"\nimport "abla/process/signal"\nfun main { val reader = stdinLines()\n'
const watch = 'val watch = watchSignals([signalInterrupt])\n'
const readTail = 'val r = reader.readLineWatching(watch, 128) }\nawait t }'
for (const both of [false,true]) {
  const input = readHead + (both ? watch : '') + 'val t = thread {\n' + (both ? '' : watch) + readTail
  const log = refused('reader-'+both,input,'thread.capture-type:reader:', 'Keep the reader', both ? 2 : 1)
  assert.equal(log.includes('thread.capture-type:watch:'),both)
  assert.doesNotMatch(log, /thread.capture-mutation/)
}

// A misspelled type can first appear inside an otherwise valid empty array.
// Report the annotation itself, not the later append and await.
const workers = 'fun main {\n    val workers: array<thread<void>> = []\n    workers.append(thread { })\n    for (worker in move(workers)) { await worker }\n}'
for (const [wrong, right, source] of [
  ['thread', 'Thread', workers],
  ['thread', 'Thread', 'fun consume(xs: array<thread<void>>) {}\nfun main {}'],
  ['map', 'Map', 'fun main { val m: map<string, int> = Map() }'],
  ['channel', 'Channel', 'import "abla/channel"\nfun main { val c: channel<int> = Channel<int>(1) }'],
  ['Array', 'array', 'fun main { val xs: Array<int> = [1] }'],
  ['String', 'string', 'fun main { val s: String = "ok" }'],
  ['Int', 'int', 'fun main { val n: Int = 1 }']
]) {
  const name = 'case-' + wrong
  const hint = 'Did you mean `' + right + '`'
  const log = refused(name, source, 'type.unknown:' + wrong, hint)
  const offset = source.indexOf(wrong, source.indexOf(':'))
  assert.ok(log.includes(name + '.ab:' + offset + ':' + (offset + wrong.length)), log)
  compile(name + '-fixed', source.slice(0, offset) + right + source.slice(offset + wrong.length))
}
compile('own-string', 'class String(val n: int)\nfun main { val x: String = String(2) }')
const badAwait = refused('failed-operation', 'fun main { val job = missing(); await job }', 'call.target:missing', 'missing')
assert.doesNotMatch(badAwait, /await.type/)
