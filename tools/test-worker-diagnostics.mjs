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
