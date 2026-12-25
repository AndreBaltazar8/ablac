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

for (const global of [false, true]) {
  const name = global ? 'global' : 'local'
  const flag = 'var done = false'
  const start = (global ? flag + '\nfun main {' : 'fun main {\n    ' + flag) + '\n    val job = thread { '
  const end = ' }\n    await job\n}'
  const log = refused(name, start + 'done = true' + end,
    global ? 'thread.mutable-global' : 'thread.capture-mutation', 'TVar(false)')
  assert.doesNotMatch(log, /Shared/)
  refused(name + '-read', start + 'done' + end,
    global ? 'thread.mutable-global' : 'thread.capture-type:done:', 'Shared')
  compile(name + '-fixed', start.replace(flag, 'var done: bool by TVar(false)') +
    'atomic { done = true }' + end)
}
refused('another-read', 'fun main {\n var done = false\n val x = true\n val t = thread { done = x }\n await t\n}',
  'thread.capture-type:x:bool', 'TVar(false)', 2)

const queue = 'var jobs: array<int> by TVar([])\nfun main { atomic {\n'
refused('append', queue + ' jobs.append(1)\n} }', 'stm.outside-mutation:jobs.append()', 'change the copy')
const replacement = queue + ' val copy = jobs.mapped { n -> n }\n copy.append(1)\n jobs = copy\n'
refused('borrow', replacement + '}\n return\n}', 'ownership.borrow-escape:lambda:nonfresh', 'cannot return the borrowed object')
compile('append-fixed', replacement + ' true\n}\n return\n}')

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
