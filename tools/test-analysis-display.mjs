// An overlay can change the explanation without changing the diagnostic's key.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const compiler = resolve(process.argv[2] ?? 'build/ablac')
const cwd = resolve('build/analysis-display')
mkdirSync(cwd, { recursive: true })
const root = resolve(cwd, 'main.ab')
const other = resolve(cwd, 'other.ab')
const uri = path => pathToFileURL(path).href
for (const path of [root, other]) writeFileSync(path, 'fun onDisk(): int = 0\n')
function snapshots(states) {
  const calls = [['initialize', { workspaceRoots: [cwd], clientName: 'display',
    clientVersion: '1', analysisMode: 'graph-v2' }]]
  for (const [i, [main, lib]] of states.entries()) {
    for (const [path, text] of [[root, main], [other, lib]]) {
      if (text !== undefined) calls.push([i ? 'document/change' : 'document/open', { uri: uri(path), text, version: i + 1 }])
    }
    calls.push(['analyze', { roots: [root], fields: ['diagnostics'] }])
  }
  const input = calls.map(([method, params], id) => JSON.stringify({ schema: 1, id: id + 1, method, params })).join('\n') + '\n'
  const r = spawnSync(compiler, ['analyze', '--stdio'], { input, cwd, encoding: 'utf8', maxBuffer: 128 << 20 })
  assert.equal(r.status, 0, r.stderr)
  const replies = r.stdout.trim().split('\n').map(line => JSON.parse(line))
  const results = []
  for (const [i, [method]] of calls.entries()) {
    if (method !== 'analyze') continue
    const docs = replies[i].result.documents
    results.push([root, other].map(path => docs.find(d => d.uri === uri(path))?.diagnostics))
  }
  return results
}

const [[fileRead]] = snapshots([['import "abla/io"\nfun main { val text = readFile("notes") }\n']])
assert.match(fileRead[0].display.help[0], /Path\("notes"\)/)
assert.ok(!fileRead[0].fixes?.some(f => f.title.includes('readLine')))

const [[calendar]] = snapshots([['import "abla/date"\nfun main { val y = utcIso8601Parse("2026-03-04").year }\n']])
assert.match(calendar[0].display.help[0], /pass the time to `utcDate`/)

const main = 'import "other.ab"\nfun main { val text: int = "1" }\n'
const lib = '// same spelling!\nfun away { val text: int = true }\n'
const changed = main.replace('"1"', 'false')
const fixed = lib.replace('true', '1')
const states = [[main, lib], [changed], ['\n' + main, fixed]]
const [first, second, third] = snapshots(states)
const local = 'error[E_SEMANTIC]: local.initializer:text'
for (const [pair, types] of [[first, ['string', 'bool']], [second, ['bool', 'bool']], [third, ['string']]]) {
  for (const [i, type] of types.entries()) {
    const d = pair[i].find(d => d.message === local)
    assert.equal(d.display.detail, 'local.initializer:text')
    assert.equal(d.display.sentence, '`text` is declared as `int`, but its initial value is `' + type + '`.')
  }
}
assert.match(first[0][0].help[0], /initializer/)
assert.match(first[0][0].display.help[0], /To read a number/)
assert.equal(third[0][0].range.start, first[0][0].range.start + 1)
assert.ok(!third[1].some(d => d.message === local))
assert.deepEqual(third, snapshots([states[2]])[0])

const [[parse], [typo], [overload], [bound], [shadow], [write]] = snapshots([
  ['fun main: int = if (true && ) 1 else 2\n'],
  ['fun main { val total = 1\nval count = totl }\n'],
  ['fun pick(x: int): int = x\nfun pick(x: bool): int = 0\nfun main: int = pick("x")\n'],
  ['import "abla/order"\nfun <T: Ordered> largest(a: T, b: T): T = if (a > b) a else b\nfun main { largest(true, false) }\n'],
  ['fun f(x: int): int { val x = 1\nx }\n'],
  ['fun main { val m: Map<string, int> = Map()\nm["k"] = 1 }\n'],
])
assert.equal(shadow[0].display.detail, 'local.shadows-parameter:x')
assert.equal(shadow[0].related.length, 1)
assert.equal(write.length, 1)
assert.equal(write[0].display.sentence, 'A map is updated with `m.set("k", 1)`.')
assert.equal(write[0].display.detail, 'index.assign-index')
assert.deepEqual(write[0].range, { start: 52, end: 53 })
const head = 'fun main { val m: Map<string, int> = Map()\n'
const [[update]] = snapshots([[head + 'm["k"] += 1 }\n']])
assert.equal(update.length, 1)
assert.equal(update[0].message, 'error[E_SEMANTIC]: index.receiver:map:string:i64')
assert.deepEqual(update[0].range, { start: 45, end: 46 })
assert.match(update[0].display.sentence, /read the old count with `\.get` and use `\?\? 0`/)
const [[items], [sorted]] = snapshots([
  [head + 'for ((k, v) in m.items()) {} }\n'],
  [head + 'val x = sorted([1])[0] }\n'],
])
assert.equal(items.length, 1)
assert.equal(items[0].message, 'error[E_SEMANTIC]: map.member:items')
assert.deepEqual(items[0].range, { start: 60, end: 61 })
assert.equal(sorted.length, 1)
assert.equal(sorted[0].message, 'error[E_SEMANTIC]: call.target:sorted')
assert.deepEqual(sorted[0].range, { start: 51, end: 57 })
assert.deepEqual(parse[0].display, { sentence: 'The `&&` operator needs a value on its right.', help: [] })
assert.match(parse[0].message, /expected an expression/)
assert.deepEqual(typo[0].display.help, ['Did you mean `total`?'])
assert.match(typo[0].help[0], /did you mean/)
assert.ok(typo[0].fixes.length)
assert.match(overload[0].display.sentence, /No overload of `pick`/)
assert.match(bound[0].display.sentence, /requires `T` to implement `Ordered`/)
console.log('analysis display: overlays, same spelling, warm edits, parser, hints, fixes, overloads and bounds')

// A repaired binding loses the hint and all of its dependents on a warm edit.
const reader = 'import "abla/csv"\nimport "abla/result"\nfun read(): Result<int> {\nvar r = csvReader("a,b") ?? return\nwhile (true) {\nval row = r.nextRow() ?? break\nval s = row[0] + row[1]\n}\nOk(0)\n}\nfun main {}\n'
const save = 'import "abla/fs"\nimport "abla/io"\nfun main {\nval saved = Path("x").writeTextAtomic("a")\nif (!saved.succeeded) println("${saved.operation} ${saved.errorCode}")\n}\n'
const [[end], [readOK], [failedWrite], [saveOK]] = snapshots([
  [reader],
  [reader.replace('val row = r.nextRow()', 'val next = r.nextRow() ?? return\nval row = next')],
  [save],
  [save.replace('writeTextAtomic', 'writeTextAtomicResult')],
])
assert.equal(end.length, 1)
assert.match(end[0].display.help.join(' '), /r\.nextRow\(\) \?\? return.*next \?\? break/)
assert.equal(readOK.length, 0)
assert.equal(failedWrite.length, 1)
assert.match(failedWrite[0].display.sentence, /writeTextAtomicResult/)
assert.equal(saveOK.length, 0)

const typed = 'fun main { val jobs: array<thread<void>> = []\njobs.append(thread { })\nfor (job in move(jobs)) { await job } }'
const [[badCase], [badAwait], [fixedCase]] = snapshots([
  [typed], ['fun main { val t = missing(); await t }'], [typed.replace('thread<void>', 'Thread<void>')]
])
assert.equal(badCase.length, 1)
assert.deepEqual(badCase[0].range, { start: typed.indexOf('thread'), end: typed.indexOf('thread') + 6 })
assert.match(badCase[0].display.help.join(' '), /Did you mean `Thread`/)
assert.equal(badAwait.length, 1)
assert.match(badAwait[0].message, /missing/)
assert.equal(fixedCase.length, 0)

const [[alias], [owned]] = snapshots([
  ['class B(var n:int)\nfun grow(var b:B) {}\nfun main { val a=B(0); val b=a; grow(b) }'],
  ['class B(var n:int)\nfun grow(var b:B) {}\nfun main { val a=B(0); grow(a) }']
])
assert.equal(alias.length, 1)
assert.equal(alias[0].display.detail, 'ownership.borrow-exclusive:grow')
assert.match(alias[0].display.sentence, /`b` is borrowed for reading, but `grow` needs writable access/)
assert.equal(owned.length, 0)
