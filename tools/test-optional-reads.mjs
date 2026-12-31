// Exercise the same reads at every use site, including the concrete
// instances of a generic that was checked first with an open T.
import assert from 'node:assert/strict'
import {writeFileSync, mkdirSync} from 'node:fs'
import {spawnSync} from 'node:child_process'

const compiler = process.argv[2] ?? 'build/ablac'
const dir = 'build/optional-reads'
mkdirSync(dir, {recursive:true})
function run(command, args, expected = 0) {
  const p = spawnSync(command, args, {encoding:'utf8'})
  assert.equal(p.status, expected, args.join(' ') + '\n' + p.stderr + p.stdout)
  return p.stderr
}

const header = `import "abla/array"
import "abla/array/query"
enum Shade { Red, Blue }
fun <T> front(xs: array<T>): T? = xs.first()
`
const types = [
  ['int','42'], ['f64','0.5'], ['bool','true'], ['Shade','Shade.Blue'], ['string','"text"']
]
let good = header
for (const [i, [t]] of types.entries()) {
  good += `
class Box${i}(var item: ${t}?)
fun first${i}(xs: array<${t}>): ${t}? = xs.first()
fun last${i}(xs: array<${t}>): ${t}? { val copy = xs.last(); copy }
fun pass${i}(value: ${t}?): ${t}? = value
fun same${i}(a: ${t}?, b: ${t}?): bool {
    if (a == null) return b == null
    if (b == null) return false
    a == b
}
fun use${i}(xs: array<${t}>, expected: ${t}?): bool {
    val ys: array<${t}?> = []
    ys.append(xs.last())
    val box = Box${i}(null)
    box.item = xs.getOrNull(0)
    val read: () -> ${t}? = { -> xs.last() }
    val hit = xs.firstOrNull { x -> true }
    return same${i}(first${i}(xs), expected) && same${i}(last${i}(xs), expected) &&
        same${i}(ys[0], expected) && same${i}(box.item, expected) && same${i}(read(), expected) &&
        same${i}(pass${i}(xs.first()), expected) && same${i}(front(xs), expected) && same${i}(hit, expected) &&
        same${i}(ys.getOrNull(0), expected) && xs.getOrNull(2) == null
}
`
}
good += 'fun main: int {\n'
for (const [i, [t,v]] of types.entries()) {
  good += `    val empty${i}: array<${t}> = []
    if (!use${i}([${v}], ${v}) || !use${i}(empty${i}, null)) return ${i+1}
`
}
good += '    0\n}\n'
const file = dir + '/good.ab'
writeFileSync(file, good)
run(compiler,['check',file])
run(compiler,['run',file])
for (const flags of [['--fast'], []]) {
  run(compiler,['build',...flags,file,'-o',dir+'/good'])
  run(dir+'/good',[])
}

for (const [i,t] of ['Row','array<int>','Ticket'].entries()) {
  const bad = dir + '/lent' + i + '.ab'
  writeFileSync(bad, header + `
class Row(var x: int)
resource class Ticket(val x: int) { fun drop(): void { return } }
class Box(var item: ${t}?)
fun direct(xs: array<${t}>): ${t}? = xs.first()
fun local(xs: array<${t}>): ${t}? { val copy = xs.last(); copy }
fun appendTo(xs: array<${t}>, var ys: array<${t}?>) { ys.append(xs.last()) }
fun store(xs: array<${t}>, var box: Box) { box.item = xs.first(); return }
fun consume(var item: ${t}?) {}
fun pass(xs: array<${t}>) { consume(xs.first()) }
fun callback(xs: array<${t}>) { val read: () -> ${t}? = { -> xs.last() } }
fun generic(xs: array<${t}>): ${t}? = front(xs)
fun main {}
`)
  const errors = run(compiler,['check',bad],1)
  for (const reason of [
    'borrow-escape:function.direct', 'borrow-escape:function.local',
    'borrow-store:append', 'borrow-store:field.item', 'borrow-exclusive:consume',
    'borrow-escape:lambda', 'borrow-escape:function.front<'
  ]) assert.ok(errors.includes('detail: ownership.' + reason), reason + '\n' + errors)
}

const mismatch = dir + '/nullable.ab'
writeFileSync(mismatch, 'fun main { val xs = [1]; xs.append(xs.last()) }')
const message = run(compiler,['check',mismatch],1)
assert.equal(message.match(/^error\[/gm)?.length, 1, message)
assert.match(message,/may be null.*`int`/)
assert.match(message,/^help: .*`\?\?`/m)
assert.match(message,/^detail: append.value$/m)
assert.doesNotMatch(message,/borrow/)

// An independently readable string can still belong to a region.
const region = dir + '/region.ab'
writeFileSync(region, `fun main {
    val outer: array<string?> = []
    val n = region {
        val words = ["a" + "b"]
        outer.append(words.last())
        words.size
    }
}`)
assert.match(run(compiler,['check',region],1), /detail: region.escape:append/)
