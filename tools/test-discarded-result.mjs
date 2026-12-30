// Check statement contexts, cached runs, and a live editor change.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const compiler = resolve(process.argv[2] || 'build/ablac')
const root = resolve('build/discarded-result')
const cwd = resolve(root, 'app')
rmSync(root, { force: true, recursive: true })
mkdirSync(cwd, { recursive: true })
const env = { ...process.env, ABLA_CACHE_DIR: resolve(root, 'cache') }
const code = 'W_DISCARDED_RESULT'
const site = /^warning\[W_DISCARDED_RESULT\]: /gm
const write = (file, text) => writeFileSync(resolve(cwd, file), text + '\n')
// (The service's replies to this file hold the library's whole index five times: 67 MB. Past maxBuffer Node stops it.)
function invoke(args, input, extra = {}) {
  const { status, stderr, stdout } = spawnSync(compiler, args, {
    cwd, env: { ...env, ...extra }, encoding: 'utf8', input, maxBuffer: 512 << 20
  })
  assert.equal(status, 0, args.join(' ') + '\n' + stderr.slice(-2000))
  return { stderr, stdout }
}
function check(args, count, extra) {
  const { stderr, stdout } = invoke(args, undefined, extra)
  assert.equal((stderr.match(site) || []).length, count, args.join(' ') + '\n' + stderr)
  return stderr + (args[0] === '--emit-llvm' ? '' : stdout)
}
const lib = 'import "abla/result"\nfun save(): Result<int> = failed<int>("save.full", "disk full")\n'
const threadSource = lib + `fun main {
    val worker = thread { save() }
}`
const repaired = threadSource.replace('\n}', `
    when (await worker) {
        is Ok -> println("ok")
        is Err -> println("failed")
    }
}`).replace('import "abla/result"', 'import "abla/io"\nimport "abla/result"')
write('threads.ab', threadSource)
const headline = 'The thread bound to `worker` returns a Result that is never checked. Leaving the scope waits for it but discards any failure.'
const guidance = 'Check the result with `when (await worker)` or start the name with `_` to ignore it deliberately.'
for (const args of [['build', 'threads.ab', '-o', 'threads'], ['run', 'threads.ab'], ['--emit-llvm', 'threads.ab']]) {
  const log = check(args, 1)
  assert.ok(log.includes(headline) && log.includes(guidance), log)
  assert.doesNotMatch(log, /never starts|W_DISCARDED_TASK/)
}
write('threads.ab', repaired)
assert.equal(invoke(['run', 'threads.ab']).stdout, 'failed\n')
check(['--emit-llvm', 'threads.ab'], 0)
write('threads.ab', lib + `fun launch(): Thread<Result<int>> {
    val returned = thread { save() }
    move(returned)
}
fun join(own job: Thread<Result<int>>): Result<int> = await job
fun main {
    val fromCall = launch()
    var mutable = thread { save() }
    val _skipped = thread { save() }
    val plain = thread { 42 }
    val used = thread { save() }
    val _answer = await used
    val passing = launch()
    val _joined = join(move(passing))
    val stored = launch()
    val _jobs = [move(stored)]
    val captured = launch()
    val _closure = move { await captured }
}`)
const unusedWorkers = check(['--emit-llvm', 'threads.ab'], 2)
for (const name of ['fromCall', 'mutable']) assert.ok(unusedWorkers.includes('when (await ' + name + ')'))
write('own.ab', 'class Result<T>(val data: T)\nfun main { val other = thread { Result(1) } }')
check(['--emit-llvm', 'own.ab'], 0)
const main = lib + 'fun main {\n    save()\n    return\n}\n'
write('main.ab', main)
const one = check(['--emit-llvm', 'main.ab'], 1)
assert.match(one, /This statement discards a Result without checking for failure\./)
assert.match(one, /main.ab:4:5/)
assert.match(one, /val _ignored =/)
assert.doesNotMatch(one, /\?\? return/)
for (const options of [[], ['--fast']]) {
  const result = check(['test', 'main.ab', ...options], 1)
  assert.match(result, /1 passed, 0 failed/)
}
for (let i = 0; i < 2; i++) {
  check(['build', 'main.ab', '--fast', '-o', 'app'], 1)
  check(['run', '--built', 'main.ab'], 1)
  const log = check(['run', 'main.ab'], 1, { ABLA_JIT_CACHE_TRACE: '1' })
  if (i) assert.match(log, /\[jit-cache\] hit/)
}
assert.match(check(['fix', '--check', 'main.ab'], 1), /would apply 0 fix/)

function lines(text, positions) {
  write('cases.ab', text)
  const log = check(['--emit-llvm', 'cases.ab'], positions.length)
  const actual = [...log.matchAll(/--> .*cases\.ab:(\d+):/g)].map(m => Number(m[1]))
  assert.deepEqual(actual.sort((a, b) => a - b), positions, log)
  return log
}
const controls = lines(lib + `fun later(): Task<Result<int>> = task { save() }
fun tail(): void { save() }
fun pass(): Result<int> { save() }
fun take(f: () -> void): void { f() }
fun main {
    save()
    val _ignored = save()
    later()
    val _done = await later()
    await later()
    take { save() }
    tail()
}`, [4, 8, 10, 12, 13])
assert.match(controls, /The task never starts here/)
assert.doesNotMatch(controls, /W_DISCARDED_TASK/)
lines('fun main { thread { 3 } }', [])
assert.doesNotMatch(check(['--emit-llvm', 'cases.ab'], 0), /W_DISCARDED_TASK/)
write('tasks.ab', `fun later(): Task<int> = task { 1 }
fun tail(): void { later() }
fun take(f: () -> void): void { f() }
fun main {
    task { 2 }
    later()
    if (true) later()
    for (n in [1]) { later() }
    take { later() }
    val never = task { 3 }
    val missing = later()
    val _ignored = later()
    val next = later()
    val _moved = move(next)
    val waiting = later()
    val _items = [move(waiting)]
    val started = later()
    val _value = await started
    val _answer = await later()
    tail()
    later()
}`)
for (const args of [['--emit-llvm', 'tasks.ab'], ['test', 'tasks.ab', '--fast'],
    ['run', 'tasks.ab'], ['run', '--built', 'tasks.ab'], ['fix', '--check', 'tasks.ab']]) {
  const log = check(args, 0)
  assert.equal((log.match(/warning\[W_DISCARDED_TASK\]/g) || []).length, 9, log)
  assert.match(log, /await never/)
  assert.match(log, /await missing/)
  assert.match(log, /without starting it/)
}
assert.match(controls, /val _ignored = await/)
lines(lib + `fun keep(f: () -> Result<int>): Result<int> = f()
fun main {
    val _kept = keep { save() }
    var r = save()
    r = save()
    if (true) save()
    if (true) { save() }
    for (n in [1,2]) { save() }
    while (false) save()
    do { save() } while (false)
    val pending = task { save() }
    pending
    save()
}`, [8, 9, 10, 11, 12, 14, 15])
lines(`class Result<T>(val index: T)
fun main {
    Result<int>(1)
    return
}`, [])
const generic = lines(lib + `fun <T> give(x: T): T = x
fun <T> saveAs(x: T): Result<T> = Ok(x)
fun <T> use(x: T): void {
    saveAs(x)
    give(x)
    x
    return
}
fun forward(): Result<int> {
    save()
    Ok(2)
}
fun main {
    use(1)
    use("hi")
    use(save())
    give(save())
    return
}`, [6, 12])
assert.equal(generic.match(/\?\? return/g)?.length, 1)
assert.doesNotMatch(generic, /__abla_generic_/)
lines(lib + `class Box<T>(val x: T) {
    fun read(): T = this.x
    fun checked(): Result<T> = Ok(this.x)
}
fun <T> callback(f: () -> T): void {
    f()
    return
}
fun main {
    val box = Box<Result<int>>(save())
    box.read()
    box.checked()
    callback<Result<int>> { save() }
    return
}`, [14])
const stored = lines(lib + `fun main {
    val pending = task { save() }
    pending
    val _result = await pending
}`, [5])
assert.doesNotMatch(stored, /won't run/)
lines(lib + `resource class Ticket(val number: int) {
    fun drop(): void {}
}
fun issue(): ResourceResult<Ticket> = ResourceOk<Ticket>(Ticket(1))
fun main {
    issue()
    return
}`, [])
write('../outside.ab', lib + 'fun other(): void { save() }')
lines('import "../outside.ab"\nfun main { other() }', [])

const uri = pathToFileURL(resolve(cwd, 'main.ab')).href
const calls = [['initialize', { workspaceRoots: [cwd], clientName: 'discarded-result',
  clientVersion: '1', analysisMode: 'graph-v2' }]]
for (const [i, text] of [main, main.replace('    save()', '    val _ignored = save()'), main].entries()) {
  calls.push([i ? 'document/change' : 'document/open', { uri, text, version: i + 1 }], ['analyze', {}])
}
// Keep both buffers open while only one changes. Each snapshot must include
// the unchanged file's warning too, at the current source offset.
const other = resolve(cwd, 'other.ab')
const otherUri = pathToFileURL(other).href
let first = 'import "other.ab"\nfun main {\n    other()\n    save()\n    return\n}\n'
let second = lib + 'fun other(): void { save() }\n'
const snapshots = []
function edit(target, version, text) {
  calls.push([version === 1 ? 'document/open' : 'document/change', { uri: target, version, text }])
}
function snapshot() {
  snapshots.push([calls.length, first, second])
  calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ['diagnostics'] }])
}
edit(otherUri, 1, second)
edit(uri, 4, first)
snapshot()
edit(uri, 5, first += '// after main\n')
snapshot()
edit(uri, 6, first = '\n' + first)
snapshot()
edit(otherUri, 2, second = '// before helper\n' + second)
snapshot()
edit(uri, 7, first = first.replace('    save()', '    val _ignored = save()'))
snapshot()
const taskVersion = calls.length
for (const [i, suffix] of ['', '; val _value = await job'].entries()) {
  edit(uri, 8 + i, 'fun main { task { 2 }; val job = task { 1 }' + suffix + ' }\n')
  calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')] }])
}
const loopVersion = calls.length
const shrink = 'W_LOOP_SHRINKS_ARRAY'
// The generic body check is the only visit to an unused template. Its sites
// must survive discovery, and concrete instances must not duplicate them.
{
  const body = `    val b = [1, 2]
    for (x in b) b.clear()
    val dead = int(n)
    n == 4
    i`
  const generic = `fun <T> middle(i: T, n: int, spare: int): T {
${body}
}
`
  const ordinary = name => `fun ${name}(i: int, n: int, spare: int): int {
${body}
}
`
  const samples = {
    unused: generic + 'fun main { }',
    once: generic + 'fun main { val _a = middle(1, 2, 3) }',
    twice: generic + 'fun main { val _a = middle(1, 2, 3); val _b = middle("a", 2, 3) }',
    method: `class Box<T>(val value: T) { fun middle(i: T, n: int, spare: int): T {
${body}
} }
fun main { }`,
    mixed: ordinary('first') + generic + ordinary('last') + 'fun main { }'
  }
  for (const [name, text] of Object.entries(samples)) {
    const file = 'warning-body-' + name + '.ab'
    write(file, text)
    const expected = name === 'mixed' ? 3 : 1
    const emit = invoke(['--emit-llvm', file]).stderr
    const lint = invoke(['build', '--fast', '--offline', '--no-cache', '--warn-unused-locals',
      '--warn-unused-parameters', '--warn-redundant-conversions', file, '-o', 'warning-body']).stderr
    for (const [log, kinds] of [[emit, ['loop', 'comparison']],
      [lint, ['loop', 'comparison', 'local', 'parameter', 'conversion']]]) {
      for (const kind of kinds) {
        const offsets = [...log.matchAll(/^source\[(\w+)\]:[^:]+:(\d+):/gm)]
          .filter(m => m[1] === kind).map(m => Number(m[2]))
        assert.equal(offsets.length, expected, log)
        assert.deepEqual(offsets, [...new Set(offsets)].sort((a, b) => a - b), log)
      }
    }
    // fix reports statement warnings, with line numbers instead of offsets.
    const fix = spawnSync(compiler, ['fix', '--check', file], { cwd, env, encoding: 'utf8' })
    assert.equal(fix.status, 1, fix.stdout + fix.stderr)
    assert.equal(fix.stderr.split(shrink).length - 1, expected, fix.stderr)
    const lines = [...fix.stderr.matchAll(/--> .*?:(\d+):\d+/g)].map(m => Number(m[1]))
    assert.deepEqual(lines, [...text.matchAll(/b\.clear\(\)/g)].map(m => text.slice(0, m.index).split('\n').length), fix.stderr)
  }
}
// The first loop needs no discovery. The second is checked early to resolve
// the call. Neither that probe nor the full cross-check may publish its site.
for (const [name, declarations, call] of [
  ['overload', 'fun pick(i: int): int = i\nfun pick(s: string): int = s.size', 'pick(1)'],
  ['generic', 'fun <T> keep(i: T): T = i', 'keep(1)']
]) {
  const file = 'warning-order-' + name + '.ab'
  const source = `${declarations}
fun early { val a = [1]; for (x in a) a.clear() }
fun main { val b = [${call}]; for (x in b) b.clear() }
`
  write(file, source)
  for (const enabled of ['0', '1']) {
    const log = invoke(['--emit-llvm', file], undefined, { ABLA_OVERLOAD_CHECK: enabled }).stderr
    assert.equal(log.split(shrink).length - 1, 2, log)
    const first = log.indexOf(':' + source.indexOf('a.clear()') + ':')
    const second = log.indexOf(':' + source.indexOf('b.clear()') + ':')
    assert.ok(first >= 0 && second > first, log)
  }
}
const loop = 'fun main { val a = [1, 2]; for (x in a) { if (x == 1) a.clear() } }\n'
for (const [i, text] of [loop, loop.replace('a.clear()', '{ a.clear(); break }')].entries()) {
  edit(uri, 10 + i, text)
  calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ["diagnostics"] }])
}
write('loop.ab', loop)
const loopLog = invoke(['fix', '--check', 'loop.ab']).stderr
assert.match(loopLog, /W_LOOP_SHRINKS_ARRAY/)
assert.match(loopLog, /filter.*backwards/)
for (const [body, count] of [
  ['a.removeAt(0)', 1], ['a.removeLast()', 1], ['a.removeLastOrNull()', 1],
  ['a.takeAt(0)', 1], ['a.truncate(0)', 1], ['a.clear(); continue', 1],
  ['a.append(x)', 0], ['a.clear(); break', 0], ['if (x == 1) { a.clear(); other.clear(); return }', 0],
  ['a.clear(); if (x == 1) break else return', 0], ['a = other; a.removeAt(0)', 0],
  ['if (x == 1) { val a = [1]; a.clear() }', 0], ['other.removeLast()', 0]
]) {
  write('loop.ab', `import "abla/array"\nfun main { var a = [1, 2]; val other = [3]; for (x in a) { ${body} } }`)
  const log = invoke(['--emit-llvm', 'loop.ab']).stderr
  assert.equal(log.split(shrink).length - 1, count, body + '\n' + log)
}
const lost = `fun main {
    val groups = Map<string,array<string>>()
    val key = "a"
    val path = "b"
    (groups.get(key) ?? []).append(path)
    val existing = groups.get(key) ?? []
    existing.append(path)
    (groups.get(key) ?? existing).append(path)
    val counts = Map<string,Map<string,int>>()
    (counts.get(key) ?? Map<string,int>()).set(key, 1)
}`
write('lost.ab', lost)
for (const args of [['--emit-llvm', 'lost.ab'], ['fix', '--check', 'lost.ab']]) {
  const log = invoke(args).stderr
  assert.equal(log.split('W_LOST_MAP_UPDATE').length - 1, 2, log)
  assert.ok(log.includes('if (!groups.has(key)) groups.set(key, [])'), log)
  assert.ok(log.includes('val bucket = groups.get(key) ?? return'), log)
  assert.ok(log.includes('bucket.append(path)'), log)
  assert.ok(log.includes('counts.set(key, Map<string,int>())'), log)
}
const copyCode = 'W_DISCARDED_ARRAY_COPY'
const copies = `import "abla/array/query"
import "abla/text"
class Custom { fun mapped(): array<int> = [2]; fun sorted(): array<int> = [2] }
fun keep(a: array<int>): array<int> = a.filter { x -> x > 0 }
fun visit(f: () -> void) { f() }
fun tail(): void { [1].mapped { x -> x + 1 } }
fun main {
    val a = [3, 1]
    a.sortedBy { x, y -> x < y }
    a.sorted()
    ["b", "a"].sorted()
    [u64(2), u64(1)].sorted()
    if (true) a.filter { x -> x > 1 }
    visit { a.mapped { x -> x * 2 } }
    for (n in [1]) a.filter { x -> x == n }
    val _ignored = a.mapped { x -> x + 1 }
    var kept = keep(a)
    kept = a.sortedBy { x, y -> x < y }
    Custom().mapped()
    Custom().sorted()
    val _sorted = a.sorted()
    a.filter { x -> x > 1 }.size
    tail()
}
`
write('copies.ab', copies)
for (const args of [['--emit-llvm', 'copies.ab'], ['fix', '--check', 'copies.ab']]) {
  const log = invoke(args).stderr
  assert.equal(log.split(copyCode).length - 1, 8, log)
  assert.match(log, /val sorted =/)
  assert.match(log, /val _ignored =/)
  assert.doesNotMatch(log, /__abla_/)
}
const saveCode = 'W_DISCARDED_FILE_WRITE'
write('save.ab', `import "abla/fs"
import "abla/sys/linux/net"
class Log { fun writeText(s: string): bool = true }
fun save(): FileWriteResult = Path("notes").writeTextAtomicResult("ok")
fun kept(): bool = Path("notes").writeTextAtomic("hello")
fun tail(): void { Path("other").writeText("bye") }
fun main {
    val p = Path("notes")
    p.writeText("a")
    if (true) p.appendText("b")
    p.writeTextAtomic("c")
    p.writeTextAtomicResult("d")
    val anchored = AnchoredPath("notes")
    anchored.writeText("a")
    anchored.appendText("b")
    anchored.writeTextAtomic("c")
    anchored.writeTextAtomicResult("d")
    save()
    val _ignored = p.writeText("e")
    val _ignoredSave = save()
    if (!p.writeTextAtomic("f")) return
    if (!save().succeeded) return
    Log().writeText("user method")
    SocketWriteResult(0, "closed", 0)
    for (n in [1]) p.appendText("line")
    tail()
}
`)
for (const args of [['--emit-llvm', 'save.ab'], ['fix', '--check', 'save.ab']]) {
  const log = invoke(args).stderr
  assert.equal(log.split(saveCode).length - 1, 11, log)
  for (const name of ['writeText', 'appendText', 'writeTextAtomic'])
    assert.ok(log.includes('if (!path.' + name + '(text))'), log)
  assert.equal(log.split('This statement discards a FileWriteResult').length - 1, 3, log)
  assert.match(log, /saved\.errorCode/)
  assert.match(log, /val _ignored =/)
}
write('user-type.ab', 'class FileWriteResult {}\nfun main { FileWriteResult() }')
assert.doesNotMatch(invoke(['--emit-llvm', 'user-type.ab']).stderr, /W_DISCARDED_FILE_WRITE/)
const copyVersion = calls.length
for (const [i, prefix] of ['', 'val sorted = '].entries()) {
  edit(uri, 12 + i, 'fun main: void { val a = [2, 1]; ' + prefix + 'a.sortedBy { x, y -> x < y } }\n')
  calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ['diagnostics'] }])
}
const saveVersion = calls.length
for (const [i, prefix] of ['', 'val _ignored = '].entries()) {
  edit(uri, 14 + i, 'import "abla/fs"\nfun main: void { ' + prefix + 'Path("notes").writeText("a") }\n')
  calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ['diagnostics'] }])
}
const lostVersion = calls.length
edit(uri, 16, lost)
calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ['diagnostics'] }])
const threadVersion = calls.length
for (const [i, text] of [threadSource, repaired].entries()) {
  edit(uri, 17 + i, text)
  calls.push(['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ['diagnostics'] }])
}
const input = calls.map(([method, params], i) => JSON.stringify({ schema: 1, id: i + 1, method, params })).join('\n') + '\n'
const replies = invoke(['analyze', '--stdio'], input).stdout.trim().split('\n').map(s => JSON.parse(s))
for (const i of [0, 1]) {
  const doc = replies[threadVersion + 2 * i + 1].result.documents.find(d => d.uri === uri)
  assert.deepEqual(doc.diagnostics.filter(d => d.severity !== 'warning'), [])
  const warnings = doc.diagnostics.filter(d => d.code === code)
  assert.equal(warnings.length, 1 - i)
  if (!i) {
    assert.equal(warnings[0].range.start, threadSource.indexOf('val worker'))
    assert.equal(warnings[0].message, `warning[${code}]: ${headline}`)
    assert.deepEqual(warnings[0].help, [guidance])
  }
}
{
  const lostDoc = replies[lostVersion + 1].result.documents.find(d => d.uri === uri)
  const updates = lostDoc.diagnostics.filter(d => d.code === 'W_LOST_MAP_UPDATE')
  assert.equal(updates.length, 2)
  assert.ok(JSON.stringify(updates).includes('bucket.append(path)'))
}
for (const i of [0, 1]) {
  const saveDoc = replies[saveVersion + 2 * i + 1].result.documents.find(d => d.uri === uri)
  assert.deepEqual(saveDoc.diagnostics.filter(d => d.severity !== 'warning'), [])
  assert.equal(saveDoc.diagnostics.filter(d => d.code === saveCode).length, 1 - i)
  const copyDoc = replies[copyVersion + 2 * i + 1].result.documents.find(d => d.uri === uri)
  assert.deepEqual(copyDoc.diagnostics.filter(d => d.severity !== 'warning'), [])
  assert.equal(copyDoc.diagnostics.filter(d => d.code === copyCode).length, 1 - i)
  const loopDoc = replies[loopVersion + 2 * i + 1].result.documents.find(d => d.uri === uri)
  assert.deepEqual(loopDoc.diagnostics.filter(d => d.code === shrink).map(d => d.range.start),
    i ? [] : [loop.indexOf('a.clear')])
  const doc = replies[taskVersion + 2 * i + 1].result.documents.find(d => d.uri === uri)
  assert.equal(doc.diagnostics.filter(d => d.code === 'W_DISCARDED_TASK').length, 2 - i)
}
for (const i of [2, 4, 6]) {
  const doc = replies[i].result.documents.find(d => d.uri === uri)
  const warnings = doc.diagnostics.filter(d => d.code === code)
  assert.equal(warnings.length, i === 4 ? 0 : 1, JSON.stringify(doc.diagnostics))
  for (const w of warnings) {
    assert.equal(w.severity, 'warning')
    assert.equal(w.range.start, main.lastIndexOf('save()'))
    assert.equal(w.fixes?.length || 0, 0)
    assert.ok(w.help.some(h => h.includes('val _ignored')))
  }
}
for (const [i, a, b] of snapshots) {
  const result = replies[i].result
  assert.ok(result.complete, JSON.stringify(result.issues))
  for (const [target, text] of [[uri, a], [otherUri, b]]) {
    const doc = result.documents.find(d => d.uri === target)
    const warnings = doc.diagnostics.filter(d => d.code === code)
    assert.deepEqual(warnings.map(w => w.range.start),
      text.includes('_ignored') ? [] : [text.lastIndexOf('save()')], JSON.stringify(doc.diagnostics))
  }
}
console.log('discarded Result: statements, tasks, generics, caches, tests, fix and editor passed')
