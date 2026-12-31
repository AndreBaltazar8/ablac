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
  if (code === 'kernel.tile-stride') assert.doesNotMatch(record, /^help: .*extension_Kernel/m)
  const line = record.split('\n')[0]
  assert.ok(!line.includes(']: ' + code) && !line.includes('__abla_'), line)
  for (const name of names) {
    const found = /^\w+$/.test(name) ? line.split(/\W+/).includes(name) : line.includes(name)
    assert.ok(found, code + ' missing ' + name + '\n' + line)
  }
  return r.stderr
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

check('mutex.with.result', `class Job(var id: int)
resource class B(val job: Job)
fun job(var b: B): Job = b.job
fun main { val x = Mutex(B(Job(1))).with(job) }`)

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

// Generic and constant arguments
check('const.argument', `fun f(const n:int):int = n
fun g(k:int):int = f(k)
fun main {}`, ['f'])

check('const.argument', `fun scale(x:int, const amount:int):int=x*amount
fun use(n:int):int=scale(2,n)
fun main {}`, ['scale'])

check('const.argument-type', `fun f(const n:int):int = n
fun main { f(true) }`, ['f'])

check('const.argument-type', `fun choose(x:int,const flag:bool):int=if(flag) x else 1
fun main:int=choose(1,2)`, ['choose'])

check('const.copies', `fun l11(
const a1: int, const a2: int, const a3: int, const a4: int, const a5: int, const a6: int,
const a7: int, const a8: int, const a9: int, const a10: int, const a11: int
): int = a1 + a11
fun l10(const a1: int, const a2: int, const a3: int, const a4: int, const a5: int, const a6: int,
const a7: int, const a8: int, const a9: int, const a10: int): int =
l11(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, 0) + l11(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, 1)
fun l9(const a1: int, const a2: int, const a3: int, const a4: int, const a5: int, const a6: int,
const a7: int, const a8: int, const a9: int): int =
l10(a1, a2, a3, a4, a5, a6, a7, a8, a9, 0) + l10(a1, a2, a3, a4, a5, a6, a7, a8, a9, 1)
fun l8(const a1: int, const a2: int, const a3: int, const a4: int, const a5: int, const a6: int,
const a7: int, const a8: int): int =
l9(a1, a2, a3, a4, a5, a6, a7, a8, 0) + l9(a1, a2, a3, a4, a5, a6, a7, a8, 1)
fun l7(const a1: int, const a2: int, const a3: int, const a4: int, const a5: int, const a6: int,
const a7: int): int =
l8(a1, a2, a3, a4, a5, a6, a7, 0) + l8(a1, a2, a3, a4, a5, a6, a7, 1)
fun l6(const a1: int, const a2: int, const a3: int, const a4: int, const a5: int, const a6: int): int =
l7(a1, a2, a3, a4, a5, a6, 0) + l7(a1, a2, a3, a4, a5, a6, 1)
fun l5(const a1: int, const a2: int, const a3: int, const a4: int, const a5: int): int =
l6(a1, a2, a3, a4, a5, 0) + l6(a1, a2, a3, a4, a5, 1)
fun l4(const a1: int, const a2: int, const a3: int, const a4: int): int =
l5(a1, a2, a3, a4, 0) + l5(a1, a2, a3, a4, 1)
fun l3(const a1: int, const a2: int, const a3: int): int =
l4(a1, a2, a3, 0) + l4(a1, a2, a3, 1)
fun l2(const a1: int, const a2: int): int =
l3(a1, a2, 0) + l3(a1, a2, 1)
fun l1(const a1: int): int =
l2(a1, 0) + l2(a1, 1)
fun main: int = l1(0) + l1(1)`)

check('const.default', `fun f(const n:int=1) {}
fun main {}`, ['f', 'n'])

check('const.default', `fun test(const ok:bool=true):bool=ok
fun main {}`, ['test', 'ok'])

check('const.function-value', `fun f(const n:int):int = n
fun g = f
fun main {}`, ['f'])

check('const.function-value', `fun check(const yes:bool):bool=yes
fun main { val pred=check }`, ['check'])

check('const.overloaded', `fun f(const n:int) {}
fun f(n:bool) {}
fun main {}`, ['f'])

check('const.overloaded', `fun select(const yes:bool):bool = yes
fun select(x:string):string=x
fun main {}`, ['select'])

check('const.reserved', `fun twice(const n:int):int = n
fun twice__abla_const_2():int = 2
fun main {}`)

check('const.shadowed', `fun f(const n:int):int { val n = 1; n }
fun main {}`, ['f', 'n'])

check('const.shadowed', `fun check(const ready:bool) { val ready=false }
fun main {}`, ['check', 'ready'])

check('const.site', `class A { fun f(const x:int) {} }
fun main {}`, ['f'])

check('const.site', `class Device(val size:int) { fun isReady(const flag:bool):bool = flag }
fun main {}`, ['isReady'])

check('const.type', `fun f(const n:string) {}
fun main {}`, ['f', 'n'])

check('const.type', `fun show(const price:float):float=price
fun main {}`, ['show', 'price'])

check('generic.bound-not-interface', `class Square
fun <T: Square> side(item:T):int = 0
fun main {}`, ['side', 'T'])

check('generic.bound-not-interface', `class Entry(val key:string)
fun <U: Entry> value(x:U):U=x
fun main {}`, ['value', 'U'])

check('generic.cast-arguments', `class Box<T>(val value: T)
fun bad(n: int): int = if (n is Box) n.value else 0
fun main: int = bad(1)`, ['Box'])

check('generic.cast-arguments', `class Item<T>(val data:T)
fun test(s:string):bool=s is Item
fun main {}`, ['Item'])

// A failed initializer can leave a bare test without its type arguments.
// Keep the original failure first, and keep an independent cast diagnostic.
const failed = check('generic.cast-arguments', `import "abla/result"
class Request()
fun main {
    val parsed = Request().parseJsonAs()
    if (parsed is Err) return
}`, ['parsed'])
assert.match(failed, /^error\[E_SEMANTIC\]: .*parseJsonAs/m)
assert.ok(failed.indexOf('detail: method.unknown:') < failed.indexOf('detail: generic.cast-arguments:Err'), failed)

const independent = check('generic.cast-arguments', `import "abla/result"
class Box<T>(val item:T)
class Request()
fun other(n:int):bool = n is Box
fun main {
    val parsed = Request().parseJsonAs()
    if (parsed is Err) return
}`)
assert.match(independent, /cannot infer the type arguments of `Box`/)
assert.match(independent, /^detail: generic\.cast-arguments:Box$/m)
assert.match(independent, /^detail: generic\.cast-arguments:Err$/m)

check('generic.instantiation-depth', `class Box<T>(val value: T)
fun <T> deep(value: T, n: int): int = if (n == 0) 0 else deep(Box(value), n - 1)
fun main() {
}`)

check('generic.interface-method', `interface Mapper {
    fun <R> mapped(f:(int) -> R):R
}
fun main {}`, ['Mapper.mapped'])

check('generic.interface-method', `interface Printer { fun <U> print(item:U):void }
fun main {}`, ['Printer.print'])

check('generic.method-shadows', `class Holder<T>(val value: T) {
    fun <T> again(other:T):T = other
}
fun main {}`, ['Holder.again', 'T'])

check('generic.method-shadows', `class Pair<V>(val a:V) { fun <V> next(b:V):V=b }
fun main {}`, ['Pair.next', 'V'])

check('generic.overload', `fun <T> show(value: T): T = value
fun show(value: string): string = value
fun main() {}`, ['show'])

check('generic.overload', `fun read(id:int):int=id
fun <U> read(x:U,y:U):U=x
fun main {}`, ['read'])

check('generic.reference', `fun <T> first(items: array<T>): T = items[0]
fun main() {
val f = first
}`, ['first'])

check('generic.reference', `fun <U> id(value:U):U=value
fun main { val fn=id }`, ['id'])

check('function.arity', `fun twice(const n: int, x: int): int = x * n
fun main: int = twice(2)`)

check('symbol.duplicate', `fun twice(const n: int, x: int): int = x * n
fun twice__abla_const_2(x: int): int = x
fun main: int = twice(2, 1)`)

check('symbol.duplicate', `import "first.ab"
import "second.ab"
fun main {}`, ['first.ab', 'second.ab', 'string.score'], {
  'first.ab': 'fun string.score(): int = 0', 'second.ab': 'fun string.score(): int = 1'
})

check('symbol.duplicate', `import "extra.ab"
fun int.describe(): string = "mine"
fun main {}`, ['main.ab', 'extra.ab', 'int.describe'], {'extra.ab': 'fun int.describe(): string = "other"'})

check('symbol.lowered', `fun int.twice():int = this*2
fun extension_int_twice(x:int):int = x
fun main:int = 5.twice()`)

// Interfaces
check('interface.affine-into-plain', `interface I
resource class T
class C(val t:T): I
fun main {}`, ['I', 'C'])

check('interface.affine-into-plain', `interface Named { fun id():int }
resource class Job
class Holder(val job:Job):Named { fun id():int=0 }
fun main {}`, ['Named', 'Holder'])

check('interface.as-value', `interface I { fun size(): int }
fun main { val x = I }`, ['I'])

check('interface.as-value', `interface Shape
fun main { val shape=Shape }`, ['Shape'])

check('interface.cast', `class FileReadResult(val succeeded: bool, val errorCode: int)
fun main: bool = FileReadResult(true, 0) is Err`)

check('interface.cast-resource', `resource class File
fun main { val file = File(); val again = file as? File }`)

check('interface.default-ambiguous', `interface I { fun x(): int = 1 }
interface J { fun x(): int = 2 }
class C: I, J
fun main {}`, ['x', 'C'])

check('interface.default-ambiguous', `interface A { fun name():string="one" }
interface B { fun name():string="two" }
class User:A,B
fun main {}`, ['name', 'User'])

check('interface.drop-member', `interface I { fun drop(): void }
fun main {}`, ['I'])

check('interface.drop-member', `resource interface Handle { fun drop():void }
fun main {}`, ['Handle'])

check('interface.extend-unknown', `interface Shape {
}
extend Missing : Shape
fun main: int = 0`, ['Missing'])

check('interface.extend-unknown', `interface Named { fun id():int }
extend Unknown : Named
fun main {}`, ['Unknown'])

check('interface.inheritance-cycle', `interface A: B
interface B: A
fun main {}`, ['A'])

check('interface.inheritance-cycle', `interface Ring: Ring
fun main {}`, ['Ring'])

check('interface.inheritance-resource', `resource interface Handle {
}
interface Labeled : Handle {
}
fun main: int = 0`, ['Labeled', 'Handle'])

check('interface.inheritance-resource', `interface Label
resource interface Node:Label
fun main {}`, ['Node', 'Label'])

check('interface.member-conflict', `interface I { fun a(): int }
interface J: I { fun a(): bool }
fun main {}`, ['J.a', 'I'])

check('interface.member-conflict', `interface Shape { fun size(n:int):int }
interface View:Shape { fun size(n:bool):int }
fun main {}`, ['View.size', 'Shape'])

check('interface.member-untyped', `interface I { fun show() }
fun main {}`, ['I.show'])

check('interface.member-untyped', `interface Painter { fun draw(id:int) }
fun main {}`, ['Painter.draw'])

check('interface.plain-into-resource', `resource interface I { fun f(): int }
class A: I { fun f(): int = 1 }
fun main {}`, ['I', 'A'])

check('interface.plain-into-resource', `resource interface Device
class Camera:Device
fun main {}`, ['Device', 'Camera'])

check('interface.resource-into-plain', `interface I
resource class C:I
fun main {}`, ['I', 'C'])

check('interface.resource-into-plain', `interface Named { fun id():int }
resource class Job:Named { fun id():int=1 }
fun main {}`, ['Named', 'Job'])

check('interface.sealed-foreign', `import "./shapes.ab"
class Circle(val radius: int) : Shape
fun main: int = 0`, ['Shape', 'Circle'], {"shapes.ab": "sealed interface Shape\n\nclass Square(val side: int) : Shape\n"})

check('interface.sealed-foreign', `import "./shapes.ab"
class Point : Shape
fun main {}`, ['Shape', 'Point'], {"shapes.ab": "sealed interface Shape\n\nclass Square(val side: int) : Shape\n"})

// GPU kernels, vectors and secrets
check('kernel.array-index', `import "abla/kernel"
@kernel
fun sums(x: KernelF32Buffer, n: int) {
val acc = KernelArray<f32>(4)
for (k in 0 until 4) acc.set(k, x.load(k))
x.store(0, acc.get(n))
}
fun main {}`)

check('kernel.array-size', `import "abla/kernel"
@kernel
fun sums(x: KernelF32Buffer, n: int) {
val acc = KernelArray<f32>(n)
x.store(0, acc.get(0))
}
fun main {}`)

check('kernel.buffers-index', `import "abla/kernel"
@kernel
fun pick(xs: KernelBuffers<KernelF32Buffer, 2>, n: int) {
val i = kernelGlobalId()
if (i < n) xs.get(0).store(i, xs.get(2).load(i))
}
fun main {}`, ['index 2', '0 to 1'])

check('kernel.buffers-index', `import "abla/kernel"
@kernel
fun pick(xs: KernelBuffers<KernelF32Buffer, 4>, n: int) {
val i = kernelGlobalId()
if (i < n) xs.get(0).store(i, xs.get(7).load(i))
}
fun main {}`, ['index 7', '0 to 3'])

check('kernel.call', `import "abla/kernel"
import "abla/sys/linux"
@kernel
fun pid(out: KernelU32Buffer, n: int) {
val i = kernelGlobalId()
if (i < n) out.store(i, linuxProcessId())
}
fun main {}`)

check('kernel.launch-bounds', `@kernel
@launchBounds(0)
fun bad() {}
fun main {}`, ['bad'])

check('kernel.launch-bounds', `@kernel
@launchBounds(1025)
fun big(n:int) {}
fun main {}`, ['big'])

check('kernel.metal-unsupported', `import "abla/kernel"
import "abla/io"
@kernel
fun device(out: KernelF32Buffer) {
out.store(kernelGlobalId(), f32(1.0))
}
fun main {
print(kernelMsl())
}`)

check('kernel.name', `import "abla/kernel"
/** Would be the symbol of a helper named answer. */
@kernel
fun abla_k_answer(out: KernelU32Buffer) {
out.store(kernelGlobalId(), 1)
}
fun main {}`, ['abla_k_answer'])

check('kernel.name', `@kernel
fun abla_other(n:int) {}
fun main {}`, ['abla_other'])

check('kernel.operation', `import "abla/kernel"
@kernel
fun named(out: KernelU32Buffer, n: int) {
val i = kernelGlobalId()
val label = "thread $i"
if (i < n) out.store(i, label.size)
}
fun main {}`)

check('kernel.recursion', `import "abla/kernel"
fun depth(n: int): int = if (n <= 0) 0 else depth(n - 1) + 1
@kernel
fun deep(out: KernelU32Buffer, n: int) {
val i = kernelGlobalId()
if (i < n) out.store(i, depth(i))
}
fun main {}`)

check('kernel.signature', `import "abla/kernel"
@kernel
fun answer(out: KernelU32Buffer): int = kernelGlobalId()
fun main {}`)

check('kernel.tile-stride', `import "abla/kernel"
import "abla/io"
@kernel
fun narrowF32(x: KernelF32Buffer, out: KernelF32Buffer) {
out.storeTile(0, 8, x.loadTile(0, 4, false))
}
fun main { print(kernelPtx()) }`)

check('kernel.type', `import "abla/kernel"
@kernel
fun calc(out: KernelF32Buffer) {
    val acc = KernelArray<bool>(4)
    out.store(0, f32(1.0))
}
fun main {}`)

check('secret.compare', `import "abla/ct"
fun main: int { if (secretU32(1) < secretU32(2)) 1 else 0 }`)

check('secret.template', `import "abla/ct"
fun main: int = "\${secretU32(1)}".size`)

check('secret.when', `import "abla/ct"
fun main: int = when (secretU32(1)) {
secretU32(1) -> 1
else -> 0
}`)

check('simd.clmul-selector', `import "abla/simd"
@target("clmul")
fun product(s: int): u64x2 = clmul(u64x2Splat(u64(1)), u64x2Splat(u64(1)), s)
fun main: int = product(0).bitmask()`)

check('simd.equality', `import "abla/simd"
fun main: int {
val a = u32x4Splat(u32(1))
if (a < a) 0 else 1
}`)

check('simd.export', `import "abla/simd"
@export("twice")
fun twice(a: u32x4): u32x4 = a + a
fun main {}`, ['twice'])

check('simd.export', `import "abla/simd"
@export("first")
fun first(a:u32x4):u32 = a.get(0)
fun main {}`, ['first'])

check('simd.shuffle-index', `import "abla/simd"
fun main: int {
val a = u32x4Splat(u32(1))
u32x4Shuffle(a, a, 8, 0, 0, 0).bitmask()
}`, ['u32x4Shuffle'])

check('simd.shuffle-index', `import "abla/simd"
fun mix(i:int):u32x4 { val x=u32x4Splat(u32(0)); u32x4Shuffle(x,x,0,i,1,2) }
fun main {}`, ['u32x4Shuffle'])

check('simd.target-arguments', `@target() fun f():int = 1
fun main {}`, ['f'])

check('simd.target-arguments', `@target(3) fun flip(b:bool):bool = !b
fun main {}`, ['flip'])

check('simd.target-function', `@target("aes") class A
fun main {}`, ['A'])

check('simd.target-function', `@target("clmul") class Item(val tag:int)
fun main {}`, ['Item'])

check('simd.target-feature', `@target("sse2") fun f() {}
fun main {}`, ['f'])

check('simd.target-feature', `@target("missing") fun test(n:int):int=n
fun main {}`, ['test'])

check('simd.target-inline', `import "abla/simd"
@target("aes")
@inline
fun round(a: u8x16): u8x16 = a
fun main: int = round(u8x16Splat(u8(1))).bitmask()`, ['round'])

check('simd.target-inline', `@target("clmul") @inline fun inc(n:int):int=n+1
fun main {}`, ['inc'])

check('simd.target-required', `import "abla/simd"
fun main: int = if (aesEncRound(u8x16Splat(u8(1)), u8x16Splat(u8(2))).get(0) == u8(0)) 1 else 0`)

check('simd.template', `import "abla/simd"
fun main: int {
    val a = u32x4Splat(u32(1))
    val text = "$a"
    text.size
}`)

check('simd.type-name', `class u32x4(val a: int)
fun main: int = u32x4(1).a`)

check('wideint.import', `fun text(a:uint256):string = "$a"
fun main {}`)

// Annotations, compile-time code and remaining records
check('annotation.reserved', `@__abla_json_records
fun fake(n: int): int = n
fun main {}`)

check('break.unknown-label', `fun f { while (true) { break@lost } }
fun main {}`, ['lost'])

check('break.unknown-label', `fun main { for (x in [1]) { break@outer } }`, ['outer'])

check('call.overload-ambiguous', `class A {}
class B {}
fun f(a: A?, n: int = 0): int = n
fun f(b: B?, n: int = 0): int = n
fun main: int = f(null, n = 1)`)

check('compile.call-runtime', `compile fun twice(x: int): int = x * 2
fun main: int = twice(21)`, ['twice'])

check('compile.call-runtime', `compile fun enabled():bool=true
fun main { val b=enabled() }`, ['enabled'])

check('compile.capability-not-authorized', `import "abla/compiler"
#compilerGrant("filesystem.read")
fun main {}`, ['filesystem.read'])

check('compile.capability-not-authorized', `import "abla/compiler"
#compilerGrant("environment")
fun main {}`, ['environment'])

check('compile.capability-unknown', `import "abla/compiler"
#compilerGrant("files.read")
fun main {}`, ['files.read'])

check('compile.capability-unknown', `import "abla/compiler"
#compilerGrant("unknown.feature")
fun main {}`, ['unknown.feature'])

check('compile.effect-denied', `import "abla/io"
compile fun take(): string = readLine()
val text = #take()
fun main {}`)

check('compile.function-not-called', `import "abla/compiler/parser"
#compilerRegisterSubparser
fun main: int = 0`, ['compilerRegisterSubparser'])

check('compile.function-not-called', `compile fun emit():int=42
#emit
fun main {}`, ['emit'])

check('compile.runtime-local', `fun f(x:int) = #(x)
fun main {}`, ['x'])

check('compile.runtime-local', `fun count(total:int):int = #(total+1)
fun main {}`, ['total'])

check('compile.value-runtime', `import "abla/compiler"
fun main: int {
val runtimeCompiler = compiler
42
}`)

check('compile.edit-fixpoint', `import "abla/compiler"
fun tagged(): int = 1
compile fun grow(): int {
val function = compiler.findFunction("tagged")
compiler.addFunctionAnnotation(function, "tag\${compiler.annotationCount(function)}")
0
}
val marker = #grow()
fun main: int = tagged() + marker`, [], {"abla.toml": "compileCapabilities = [\"transform.library\"]\n"})

check('compile.result', `compile fun stagedGenerator(): Generator<int> = generator { yield(1) }
val NUMBERS = #stagedGenerator()
fun main: int = 0`)

check('continue.unknown-label', `fun f { while (true) { continue@lost } }
fun main {}`, ['lost'])

check('continue.unknown-label', `fun main { for (i in [1,2]) { continue@skip } }`, ['skip'])

check('declaration.block.compile-only', `import "abla/compiler"
fun consumeDeclarations(declarations: DeclarationBlock): int = 0
fun main: int = consumeDeclarations {
fun copied(): int = 42
}`)

check('defer.result', `fun main { defer { unknown } }`)

check('export.local-unbound', `@exportLocal("nobodyCalls")
fun main: int = 0`)

check('extern.export-mismatch', `extern:"c" fun x(n:int): int
@export("x") fun y(n:string):int = 1
fun main {}`)

check('field.extension-default', `class Point
var Point.missing:int
fun main {}`, ['Point.missing'])

check('field.extension-default', `class Item(val id:int)
val Item.tag:string
fun main {}`, ['Item.tag'])

check('field.extension-delegate', `class Box(var current:int) { fun getValue():int = current }
class Point
val Point.label:int by Box(1)
fun main {}`, ['Point.label'])

check('field.extension-delegate', `class Box(var current:int) { fun getValue():int = current }
class Job
val Job.count:int by Box(9)
fun main {}`, ['Job.count'])

check('field.extension-owner', `type Meters = int
var Meters.x: int = 0
fun main {}`, ['Meters'])

check('field.extension-owner', `type Distance = int
val Distance.unit:string="m"
fun main {}`, ['Distance'])

check('field.extension-reassigned', `class Point(val x: int)
val Point.born: int = 0
fun twice(): int {
val p = Point(1)
p.born = 1
p.born = 2
p.born
}
val r = #twice()
fun main: int = r`)

check('field.extension-resource', `resource class Ticket(val id: int)
class Plain(val x: int)
var Plain.t: Ticket? = null
fun main: int = 0`, ['Plain.t'])

check('field.extension-resource', `resource class Job
class Entry
val Entry.job:Job=Job()
fun main {}`, ['Entry.job'])

check('field.extension-shadows', `class Point(val x:int)
var Point.x:int = 1
fun main {}`, ['Point.x'])

check('field.extension-shadows', `class File { fun size():int=1 }
val File.size:int=0
fun main {}`, ['File.size'])

check('field.extension-type', `class Point(val x:int)
var Point.wrong:int = "x"
fun main {}`, ['Point.wrong'])

check('field.extension-type', `class Row
val Row.name:string=10
fun main {}`, ['Row.name'])

check('field.extension-untyped', `class Point(val x:int)
var Point.untyped = 1
fun main {}`, ['Point.untyped'])

check('field.extension-untyped', `class Data
val Data.ready=true
fun main {}`, ['Data.ready'])

check('float.f32-range', `fun main { val f: f32 = 1e39 }`)

check('generated.hygiene', `import "provider.ab"
fun makeBox(width: int, height: int, depth: int = 1): int = width * 100 + height * 10 + depth
fun main(): int = $generatedTargetNested()`, [], {"provider.ab": "import \"abla/compiler\"\nimport \"abla/compiler/parser\"\n\n// Subparsers that build calls with named arguments. `$name()` takes no text.\ncompile fun noArguments(cursor: ParserCursor) {\n    parserExpect(cursor, \"(\")\n    parserExpect(cursor, \")\")\n}\n\ncompile fun named(name: string, value: int): SyntaxExpression =\n    syntaxNamedArgument(name, syntaxInteger(value))\ncompile fun finalizeTargetNested(generatedName: string,\n    expression: SyntaxExpression): GeneratedModuleBuilder {\n    val module = compilerGeneratedModule(generatedName, expression)\n    val names: array<string> = []\n    val types: array<int> = []\n    val arguments: array<SyntaxExpression> = [syntaxNamedArgument(\"width\", named(\"height\", 4))]\n    compilerGeneratedExportFunction(\n        module, generatedName, names, types, compilerFindType(\"i64\"),\n        syntaxCallTarget(compilerFindFunction(\"makeBox\"), arguments)\n    )\n    module\n}\n\ncompile fun parseGeneratedTargetNested(cursor: ParserCursor): SyntaxExpression {\n    noArguments(cursor)\n    compilerRecordGeneratedExtensionRequest(\"generatedTargetNested\", \"generatedTargetNested\",\n        syntaxInteger(0), finalizeTargetNested)\n    val none: array<SyntaxExpression> = []\n    syntaxCall(\"generatedTargetNested\", none)\n}\n#compilerRegisterSubparser(\"generatedTargetNested\", parseGeneratedTargetNested)\n"})

check('generator.empty', `fun f = generator {}
fun main {}`)

check('generator.loop-control', `fun f = generator { break; yield 1 }
fun main {}`)

check('generator.result', `fun f = generator { yield 1; 2 }
fun main {}`)

check('generator.yield-position', `fun misplaced(): Generator<int> = generator {
    val x = if (true) { yield 1; 2 } else 3
    yield x
}
fun main {}`)

check('hostImport.extern', `@hostImport("env", "f") fun f():int = 1
fun main {}`)

check('identifier', `fun main {
    for (i, x in [1]) { val n = __abla_index_0 }
}`)

check('identifier', `import "provider.ab"
fun makeBox(width: int, height: int, depth: int = 1): int = width * 100 + height * 10 + depth
fun main(): int = $generatedTargetNested()`, [], {"provider.ab": "import \"abla/compiler\"\nimport \"abla/compiler/parser\"\n\n// Subparsers that build calls with named arguments. `$name()` takes no text.\ncompile fun noArguments(cursor: ParserCursor) {\n    parserExpect(cursor, \"(\")\n    parserExpect(cursor, \")\")\n}\n\ncompile fun named(name: string, value: int): SyntaxExpression =\n    syntaxNamedArgument(name, syntaxInteger(value))\ncompile fun finalizeTargetNested(generatedName: string,\n    expression: SyntaxExpression): GeneratedModuleBuilder {\n    val module = compilerGeneratedModule(generatedName, expression)\n    val names: array<string> = []\n    val types: array<int> = []\n    val arguments: array<SyntaxExpression> = [syntaxNamedArgument(\"width\", named(\"height\", 4))]\n    compilerGeneratedExportFunction(\n        module, generatedName, names, types, compilerFindType(\"i64\"),\n        syntaxCallTarget(compilerFindFunction(\"makeBox\"), arguments)\n    )\n    module\n}\n\ncompile fun parseGeneratedTargetNested(cursor: ParserCursor): SyntaxExpression {\n    noArguments(cursor)\n    compilerRecordGeneratedExtensionRequest(\"generatedTargetNested\", \"generatedTargetNested\",\n        syntaxInteger(0), finalizeTargetNested)\n    val none: array<SyntaxExpression> = []\n    syntaxCall(\"generatedTargetNested\", none)\n}\n#compilerRegisterSubparser(\"generatedTargetNested\", parseGeneratedTargetNested)\n"})

check('inline-assembly.literal-template-constraints', `trusted noescape extern:"inline-assembly" fun op(x:string,y:string): void
trusted fun f(x:string) { op(x,"") }
fun main {}`)

check('inline-assembly.scalar-parameter', `trusted noescape extern:"inline-assembly" fun op(x:string,y:string,z:string): void
trusted fun f() { op("","","") }
fun main {}`)

check('inline-assembly.scalar-result', `trusted noescape extern:"inline-assembly" fun op(x:string,y:string): string
trusted fun f() { op("","") }
fun main {}`)

check('inline-assembly.trusted-noescape', `extern:"inline-assembly" fun op(x:string,y:string): void
fun main { op("", "") }`)

check('loop.label-shadowed', `fun main { same@ while(true) { same@ while(true) {} } }`, ['same'])

check('loop.label-shadowed', `fun main { outer@ while(true) { outer@ for (i in [1]) {} } }`, ['outer'])

check('map.type', `fun main { val m = Map<int>() }`)

check('method.default', `class A { fun f(i:int = "x") {} }
fun main {}`, ['A.f'])

check('method.default', `class Box { fun put(n:string=0):string=n }
fun main {}`, ['Box.put'])

check('naked.arguments', `@naked(1) @inline trusted fun g() {}
fun main {}`)

check('naked.function', `@naked class X
fun main {}`)

check('naked.inline', `@naked(1) @inline trusted fun g() {}
fun main {}`)

check('naked.inline-assembly-body', `@naked fun f() {}
fun main {}`)

check('naked.trusted', `@naked fun f() {}
fun main {}`)

check('native.runtime-internal', `import "abla/runtime/scalar"
fun f(value:any): int = ablaRuntimeValueWord0(value)
fun main {}`)

check('native.trust', `fun main: int = __ablaRuntimeHostRegistryLast()`)

check('noinline.arguments', `@noinline(1) fun f {}
fun main {}`)

check('noinline.function', `@noinline class A
fun main {}`)

check('noinline.inline', `@inline @noinline fun f():int = 1
fun main {}`)

check('private.export', `private @export("f") fun f() {}
fun main {}`)

check('resource.drop-duplicate', `resource class R { fun drop() {}
fun drop() {} }
fun main {}`, ['R'])

check('resource.drop-duplicate', `resource class File(val path:string) { fun drop():void {}
fun drop():void {} }
fun main {}`, ['File'])

check('resource.drop-signature', `resource class R { fun drop(n:int) {} }
fun main {}`, ['R'])

check('resource.drop-signature', `resource class Token { fun drop():int=1 }
fun main {}`, ['Token'])

check('section.arguments', `@section(1) fun g {}
fun main {}`)

check('section.function', `@section(".data") class A
fun main {}`)

check('type.as-value', `type Age = int
fun f = Age
fun main {}`, ['Age'])

check('type.as-value', `type Count = int
fun main { val number=Count }`, ['Count'])

check('type.constructor-argument', `import "abla/ct"
fun main: int = int((secretU32(1) + 1).declassify())`)

check('type.constructor-arity', `type Age = int
fun f { Age() }
fun main {}`)

check('unroll.trip-count', `fun f(n: int): int {
    var t = 0
    @unroll
    while (t < n) t = t + 1
    t
}
fun main {}`)

check('wasmImport.arguments', `@wasmImport(["module", "name", "extra"])
trusted noescape extern:"c" fun tooMany(): i32
fun main {}`)

check('wasmImport.extern', `@wasmImport("module")
fun notExtern():i32 = 1
fun main {}`)

check('when.else-duplicate', `fun main { when (1) { else -> 1; else -> 2 } }`)

check('when.else-last', `fun main { when (1) { else -> 1; 0 -> 2 } }`)

check('when.empty', `fun main { when (1) {} }`)

check('when.is-type', `fun main { val a = "a"; val y = when(a) { is int -> 3; else -> 1 } }`)

check('yield.affine', `resource class B
fun f = generator { yield Shared(B()) }
fun main {}`)

check('yield.outside-generator', `fun main { yield 1 }`)

check('yield.type', `fun f = generator { yield 1; yield true }
fun main {}`)

check('assignment.unassigned', `fun choose(): int {
    var answer: int
    answer
}
fun main: int = choose()`, ['choose', 'answer'])

check('assignment.unassigned', `fun read(ok:bool):int { var value:int; if(ok) value=1; value }
fun main:int=read(true)`, ['read', 'value'])

check('operator.declaration', `import "abla/io"
class Box(val x: int)
operator fun Box.get(index: int): int = this.x + index
fun main {
    val box = Box(1)
    println("\${box[2]}")
}`)

// These three methods check keys in the same way as get and set.
for (const method of ['has', 'remove', 'take']) {
  check('map.' + method + '.key',
    'fun main { val m = Map<string, int>(); m.' + method + '(7) }',
    [method, 'string', 'int'])
}
check('map.member', 'fun main { val m = Map(); m.bad() }', ['bad'])
check('map.key-type', 'fun main { val m = Map(); m.set(missing, 1) }', ['string', 'int'])
check('index.assign-index', 'fun main { val x = 1; x[false] = 2 }', ['index', 'int'])
check('index.assign-value', 'fun main { missing[0] = 4 }', ['array'])

// An unresolved subject cannot establish missing cases. Still check the
// arms and other switches, including a known subject after an earlier error.
for (const subject of ['missing', 'n', 'true']) {
  const cwd = resolve('build/record-sentences/when-subject')
  mkdirSync(cwd, {recursive:true})
  const declaration = subject === 'missing' ? '' : 'val n = missing; '
  writeFileSync(cwd + '/main.ab', 'fun main { ' + declaration +
    'val x = when (' + subject + ') { true -> broken } }\n')
  for (const legacy of [false, true]) {
    const args = legacy ? ['--diagnostic-format=legacy'] : []
    const r = spawnSync(compiler, [...args, '--emit-llvm', 'main.ab'], {cwd, encoding:'utf8'})
    assert.equal(r.status, 1, r.stderr)
    assert.match(r.stderr, /identifier:missing@/)
    assert.match(r.stderr, /identifier:broken@/)
    assert.equal(r.stderr.includes('when.non-exhaustive:'), legacy || subject === 'true', r.stderr)
    if (!legacy && subject === 'true') assert.match(r.stderr, /missing .false./)
  }
}

// A build has a parser diagnostic here. The editor leaves the extension
// unexpanded and must explain the registration in semantic analysis.
{
  const root = resolve('tests/cases/modules')
  const requests = [
    ['initialize', {workspaceRoots:[root], clientName:'sentences', clientVersion:'1', analysisMode:'graph-v1'}],
    ['analyze', {roots:[root + '/subparser-registration-duplicate.ab']}],
    ['shutdown', {}]
  ]
  const input = requests.map(([method, params], i) =>
    JSON.stringify({schema:1, id:i+1, method, params})).join('\n') + '\n'
  const r = spawnSync(compiler, ['analyze', '--stdio'], {input, encoding:'utf8', maxBuffer:64*1024*1024})
  assert.equal(r.status, 0, r.stderr)
  const docs = JSON.parse(r.stdout.split('\n')[1]).result.documents
  const diagnostic = docs.flatMap(d => d.diagnostics ?? []).find(d => d.display?.detail === 'subparser.registration')
  assert.match(diagnostic?.display.sentence ?? '', /subparser registration/)
  assert.match(diagnostic.display.help.join(' '), /compile fun/)
}
check('for.source', 'fun main { for (n in [missing]) {} }', ['items'])
check('return.outside-function', 'val x = if (true) { return 1; 0 } else 2\nfun main {}', ['function'])
