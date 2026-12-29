// Both passes that call fail() and those that write a record directly
// need a sentence. Exercise the real record producers, including offsets.
import {strict as assert} from 'node:assert'
import {mkdirSync, writeFileSync} from 'node:fs'
import {spawnSync} from 'node:child_process'
import {resolve} from 'node:path'

const compiler = resolve(process.argv[2] ?? 'build/ablac')
let id = 0
function check(code, source, names = [], extra = {}) {
  const cwd = resolve('build/record-sentences/' + code + '-' + ++id)
  mkdirSync(cwd, {recursive:true})
  for (const [file, text] of Object.entries(extra)) writeFileSync(cwd + '/' + file, text)
  writeFileSync(cwd + '/main.ab', source + '\n')
  const r = spawnSync(compiler, ['--emit-llvm', 'main.ab'], {cwd, encoding:'utf8', stdio:['ignore','ignore','pipe']})
  assert.equal(r.status, 1, code + '\n' + r.stderr)
  const record = r.stderr.split(/^error\[/m).find(block =>
    block.split('\n').some(line => line.split(/[:@]/, 2).join(':') === 'detail: ' + code))
  assert.ok(record, code + '\n' + r.stderr)
  const line = record.split('\n')[0]
  assert.ok(!line.includes(']: ' + code) && !line.includes('__abla_'), line)
  for (const name of names) assert.ok(line.includes(name), code + '\n' + line)
}

// Regions, transactions and workers
check('region.call-retention', `extern:"c" fun retainRegionValue(value:string):void
fun main { region { retainRegionValue("hello"); 42 } }`, ['retainRegionValue'])

check('region.call-retention', `extern:"c" fun saveData(p:string):int
fun main:int=region { saveData("data") }`, ['saveData'])

check('region.control', `fun main:int { region { return 42; 0 } }`, ['return'])

check('region.control', `fun test(n:int):int { region { return n; 1 } }
fun main {}`, ['return'])

check('region.escape', `var escapedRegionGlobal="before"
fun main:int = region { escapedRegionGlobal="after"; 0 }`)

check('region.indirect-call-retention', `fun f(g:()->int) { region { g() } }
fun main {}`, ['g'])

check('region.indirect-call-retention', `fun tryIt(run:()->bool):bool = region { run() }
fun main {}`, ['run'])

check('region.noescape-effect', `extern:"c" fun retainingEffect(value: string): void
noescape fun falselySafe(value: string): void = retainingEffect(value)
fun main: int = 0`, ['falselySafe'])

check('region.noescape-effect', `extern:"c" fun sink(data:string):void
noescape fun save(name:string) { sink(name) }
fun main {}`, ['save'])

check('region.parameter-retention', `class Box(var value:string) {
    fun replace(value:string):void { this.value=value; return }
}
fun replaceThroughWrapper(holder:Box, value:string):void {
    holder.replace(value)
    return
}
fun main:int {
    val escaped=Box("before")
    region { replaceThroughWrapper(escaped, "after"); 42 }
}`, ['replaceThroughWrapper'])

check('region.parameter-retention', `class Container(var value:string) {
    fun replace(value:string):void { this.value=value; return }
}
fun put(holder:Container, value:string):void {
    holder.replace(value)
    return
}
fun main:int {
    val escaped=Container("before")
    region { put(escaped, "longer text"); 42 }
}`, ['put'])

check('region.receiver-retention', `import "abla/bytes"
fun main {
    val b = byteBuffer()
    val n = region { b.appendText("a" + "b"); 0 }
}`)

check('region.result', `fun main { val text = region { "cannot escape" } }`)

check('stm.control', `fun main { atomic { return } }`, ['return'])

check('stm.control', `fun test(i:int):int { atomic { return i; 4 } }
fun main {}`, ['return'])

check('stm.effect', `import "abla/io"
var balance: int by TVar(10)
fun main: int = atomic {
println("balance $balance")
balance
}`)

check('stm.orElse-type', `fun main { val value = atomic { 1 } orElse { "none" } }`)

check('stm.outside-atomic', `fun main { retry }`)

check('stm.resource', `resource class Ticket
fun main { val held = TVar(Ticket()) }`)

check('thread.affine-result', `resource class B
fun f = thread { B() }
fun main {}`)

check('task.affine-result', `resource class B
fun f = task { B() }
fun main {}`)

check('thread.shared-global', `val names: array<string> by lazy { ["a"] }
fun main:int { val worker = thread { names.size }; await worker }`, ['names'])

check('thread.shared-global', `val values:array<int> by lazy { [1,2] }
fun main { val task1=thread { values[0] }; val n=await task1 }`, ['values'])

check('threadShared.val', `@threadShared var x = 1
fun main {}`, ['x'])

check('threadShared.val', `@threadShared var count:int=4
fun main {}`, ['count'])

check('threadShared.library', `@threadShared val x = 1
fun main {}`, ['x'])

check('threadShared.library', `@threadShared val ready=true
fun main {}`, ['ready'])

check('cell.arity', `fun main { val x = Cell() }`)

check('cell.element-copy', `fun main { val values = Cell([1]) }`)

check('cell.get.arity', `fun main { val x = Cell(1); x.get(1) }`)

check('cell.set.arity', `fun main { val x = Cell(1).set() }`)

check('cell.set.value', `fun main { val x = Cell(1); x.set("a") }`)

check('mutex.arity', `fun main { val x = Mutex() }`)

check('mutex.clone.arity', `resource class B
fun main { val x = Mutex(B()).clone(0) }`)

check('mutex.with.result', `resource class B
fun main { val x = Mutex(B()).with { var b -> b } }`)

check('shared.arity', `fun main { val x = Shared() }`)

check('shared.clone.arity', `resource class B
fun f { val t = Shared(B()); t.clone(1) }
fun main {}`)

check('shared.downgrade.arity', `resource class B
fun main { val x = Shared(B()).downgrade(1) }`)

check('shared.get.arity', `resource class B
fun main { val x = Shared(B()).get(1) }`)

check('weak.upgrade.arity', `resource class B
fun main { val x = Shared(B()).downgrade().upgrade(1) }`)
