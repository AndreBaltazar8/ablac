import {strict as assert} from 'node:assert'
import {mkdirSync, writeFileSync} from 'node:fs'
import {spawnSync} from 'node:child_process'

const compiler = process.argv[2] ?? 'build/ablac'
const dir = 'build/ownership-sentences'
mkdirSync(dir, {recursive:true})
function check(kind, first, second) {
  for (const [index, [names, text]] of [first, second].entries()) {
    const file = dir + '/' + kind + index + '.ab'
    writeFileSync(file, text + '\n')
    const r = spawnSync(compiler, ['--emit-llvm', file], {encoding:'utf8'})
    assert.equal(r.status, 1, file + '\n' + r.stderr)
    const key = 'ownership.' + kind.split('+')[0]
    const record = r.stderr.split(/^error\[/m).find(block =>
      block.split('\n').some(line => line === 'detail: ' + key || line.startsWith('detail: ' + key + ':')))
    assert.ok(record, file + '\n' + r.stderr)
    const line = record.split('\n')[0]
    assert.doesNotMatch(line, /\]: ownership\./)
    for (const name of names) assert.ok(line.includes('`' + name + '`'), file + '\n' + line)
    if (kind.endsWith('+named')) assert.doesNotMatch(r.stderr, /^error.*`borrow:/m)
    if (kind.startsWith('borrow-return-indirect'))
      assert.doesNotMatch(r.stderr, /must be `([^`]+)`, but this value is `\1`/)
  }
}

check('affine-callable-global',
  [['saved'], `val saved: FnOnce() -> int = { 1 }
fun main {}`],
  [['update'], `val update: FnMut() -> bool = { true }
fun main {}`])

check('affine-drop',
  [['clear'], `resource class B
fun f { val xs = [B()]; xs.clear() }
fun main {}`],
  [['truncate'], `resource class File
fun trim { val files = [File(),File()]; files.truncate(1) }
fun main {}`])

check('assignment-value',
  [[], `resource class T
fun f { var t=T(); val k=if(true) { t=T() } else T() }
fun main {}`],
  [[], `resource class Sock
fun reuse { var s=Sock(); val next = if(false) Sock() else { s=Sock() } }
fun main {}`])

check('await-borrow',
  [['worker'], `fun f(worker:Thread<void>) { await worker }
fun main {}`],
  [['pending'], `fun fetch(pending:Thread<int>):int = await pending
fun main {}`])

check('borrow-annotation',
  [['b'], `resource class B
fun f(owner:Shared<B>) { val b:int = owner.get() }
fun main {}`],
  [['view'], `resource class File
fun read(file:Shared<File>) { val view:string=file.get() }
fun main {}`])

check('borrow-capture',
  [['t'], `resource class T(val n:int)
fun f(t:T) = move { t.n }
fun main {}`],
  [['file'], `resource class File(val path:string)
fun reader(file:File) = move { file.path }
fun main {}`])

check('borrow-move',
  [['b'], `resource class B
fun f { val a=Shared(B()); val b=a.get(); val c=move(b) }
fun main {}`],
  [['view'], `resource class Job
fun job(j:Shared<Job>) { val view=j.get(); move(view) }
fun main {}`])

check('borrow-mutable-local',
  [['other'], `class B(var n:int)
fun f { val b = B(1); var other = b }
fun main {}`],
  [['alias'], `resource class Token
fun lock(s:Shared<Token>) { var alias=s.get() }
fun main {}`])

check('borrow-mutation',
  [['xs'], `resource class Ticket
fun <T> invalidPop(xs: array<T>): T {
    val item = xs[xs.size - 1]
    xs.truncate(xs.size - 1)
    item
}
fun main { val xs = [Ticket()]; val got = invalidPop(xs) }`],
  [['names'], `fun update(names:array<string>) { names.clear() }
fun main {}`])

check('borrow-own-alias',
  [['overlap'], `resource class Ticket
fun overlap(view:Ticket, own taken:Ticket) {}
fun main { val ticket=Ticket(); overlap(ticket,move(ticket)) }`],
  [['use'], `resource class Handle
fun use(own sink:Handle, alias:Handle) {}
fun main { val h=Handle(); use(move(h),h) }`])

check('borrow-return-extern',
  [['f'], `class B
extern:"c" fun f(x:B): borrow(x) B
fun main {}`],
  [['lookup'], `class Data(val id:int)
extern:"c" fun lookup(id:int, data:Data):borrow(data) Data
fun main {}`])

check('borrow-return-indirect-mode',
  [['callback'], `resource class Ticket(val value:int)
fun invalidMode(callback:(own: Shared<Ticket>) -> borrow(0) Ticket, own owner:Shared<Ticket>):int = callback(move(owner)).value
fun main {}`],
  [['apply'], `resource class File
fun applyTo(apply:(own: Shared<File>) -> borrow(0) File, own f:Shared<File>) { val v=apply(move(f)) }
fun main {}`])

check('borrow-return-indirect-source',
  [['callback'], `resource class Ticket(val value:int)
fun invalidIndex(callback:(Shared<Ticket>) -> borrow(1) Ticket, owner:Shared<Ticket>):int = callback(owner).value
fun main {}`],
  [['lookup'], `resource class File
fun read(lookup:(Shared<File>) -> borrow(4) File, f:Shared<File>) { val v=lookup(f) }
fun main {}`])

check('borrow-return-source-default',
  [['defaultedView'], `resource class Ticket
fun defaultedView(owner:Shared<Ticket> = Shared(Ticket())):borrow(owner) Ticket = owner.get()
fun main {}`],
  [['entry'], `resource class File
fun entry(n:int, file:Shared<File> = Shared(File())):borrow(file) File = file.get()
fun main {}`])

check('borrow-return-source-mode',
  [['consumedView'], `resource class Ticket
fun consumedView(own owner:Shared<Ticket>):borrow(owner) Ticket = owner.get()
fun main {}`],
  [['first'], `resource class File
fun first(own source:Shared<File>, n:int):borrow(source) File { return source.get() }
fun main {}`])

check('borrow-return-source-name',
  [['invalidSourceName'], `resource class Ticket
fun invalidSourceName(owner: Shared<Ticket>): borrow(missing) Ticket = owner.get()
fun main {}`],
  [['pick'], `resource class File
fun pick(n:int, source:Shared<File>):borrow(other) File = source.get()
fun main {}`])

check('borrow-return-source',
  [['f'], `resource class T
fun f(x:Shared<T>, y: Shared<T>): borrow(x) T = y.get()
fun main {}`],
  [['second'], `resource class File
fun second(a:Shared<File>, b:Shared<File>):borrow(a) File { return b.get() }
fun main {}`])

check('borrow-source',
  [['x'], `resource class B
fun f { val x = Shared(B()).get() }
fun main {}`],
  [['view'], `resource class File(val path:string)
fun read { val view=Shared(File("dir")).get() }
fun main {}`])

check('capture-move-required',
  [['ticket'], `resource class Ticket(val value:int)
fun main {val ticket=Ticket(1); val callback={ticket.value}; callback()}`],
  [['token'], `resource class Token(val id:string)
fun label { val token=Token("x"); val name={token.id}; name() }
fun main {}`])

check('fnmut-parameter-mode',
  [['invoke'], `fun invoke(callback: FnMut() -> int): int = callback()
fun main: int = 0`],
  [['run'], `fun run(n:int, action:FnMut() -> bool):bool = action()
fun main {}`])

check('fnonce-parameter-mode',
  [['invoke'], `fun invoke(callback: FnOnce() -> int): int = callback()
fun main: int = 0`],
  [['consume'], `fun consume(action:FnOnce() -> string):string { return action() }
fun main {}`])

check('global-move',
  [['pool'], `resource class T
val pool = T()
fun f():T = pool
fun main {}`],
  [['cache'], `resource class Cache
val cache=Cache()
fun init { val local=cache }
fun main {}`])

check('managed-return-borrow-contract+named',
  [['f'], `class B(var n:int)
fun f(x:B): borrow() B = x
fun main {}`],
  [['show'], `class Box(var size:int)
fun show(first:Box):borrow() Box { return first }
fun main {}`])

check('managed-return-borrow-contract',
  [['f'], `class A(var n:int)
class Pair(val x:A, val y:A)
fun f(a:A,b:A) = Pair(a,b)
fun main {}`],
  [['make'], `class Box(var size:int)
class Edge(val a:Box,val b:Box)
fun make(x:Box,y:Box):Edge = Edge(y,x)
fun main {}`])

check('mutable-alias',
  [['f'], `class A(var n:int)
fun f(var x:A, y:A) {}
fun g { val a=A(1); f(a,a) }
fun main {}`],
  [['swap'], `class Box(var size:int)
fun swap(var left:Box, var right:Box) {}
fun main { val box=Box(2); swap(box,box) }`])

check('mutable-borrow-default',
  [['descriptor'], `resource class Handle
fun descriptor(var handle:Handle = Handle()) {}
fun main {}`],
  [['connect'], `class Link(var id:int)
fun connect(port:int, var link:Link=Link(2)) {}
fun main {}`])

check('mutable-borrow-extern',
  [['mutate'], `resource class Handle
extern:"c" fun mutate(var handle:Handle):int
fun main {}`],
  [['fill'], `class Data(var n:int)
extern:"c" fun fill(id:int, var buf:Data):void
fun main {}`])

check('mutable-borrow-type',
  [['increment'], `fun increment(var value: int): int = value + 1
fun main: int = 0`],
  [['change'], `class Widget { fun change(var flag:bool) {} }
fun main {}`])

check('mutable-borrow',
  [['grow', 'other'], `class B(var n:int)
fun grow(var b:B) { b.n = 1 }
fun f(other:B) { grow(other) }
fun main {}`],
  [['appendTo', 'list'], `fun appendTo(var out:array<int>) { out.append(1) }
fun wrap(list:array<int>) { appendTo(list) }
fun main {}`])

check('once-called-again',
  [['callback'], `resource class Ticket(val value: int)
fun main: int {
val ticket = Ticket(21)
val callback = move { ticket.value }
callback() + callback()
}`],
  [['work'], `resource class File(val size:int)
fun main { val file=File(2); val work=move { file.size }; val first=work(); val again=work() }`])

check('owned-constructor-parameter',
  [['Sink'], `resource class Ticket
class Sink(own ticket:Ticket)
fun main {}`],
  [['Mail'], `resource class Addr
class Mail(val id:int, own addr:Addr)
fun main {}`])

check('owned-parameter-type',
  [['consume'], `fun consume(own value: int): int = value
fun main: int = consume(42)`],
  [['send'], `class Mail { fun send(own dest:string) {} }
fun main {}`])

check('partial-move',
  [['box'], `resource class Ticket
class TicketBox(val ticket:Ticket, val label:int)
fun readLabel(box:TicketBox):int = box.label
fun main:int {
    val box = TicketBox(Ticket(),1)
    val ticket = move(box.ticket)
    readLabel(box)
}`],
  [['pair'], `resource class File
class Pair(val a:File,val b:int)
fun read(p:Pair):int=p.b
fun main { val pair=Pair(File(),4); val file=move(pair.a); val n=read(pair) }`])

check('place-drop',
  [['box'], `resource class Token
resource class DropBox(val token:Token) { fun drop():void { return } }
fun invalid():Token { var box=DropBox(Token()); move(box.token) }
fun main {}`],
  [['job'], `resource class File
resource class Job(val file:File) { fun drop():void { return } }
fun read { val job=Job(File()); val file=move(job.file) }
fun main {}`])

check('place-move-required',
  [[], `resource class Ticket
fun main { val xs=[Ticket()]; val item=xs[0] }`],
  [[], `resource class File
class Job(val file:File)
fun read { val job=Job(File()); val file=job.file }
fun main {}`])

check('place-non-affine',
  [[], `class B(val i:int)
fun f { val b = B(1); val x = move(b.i) }
fun main {}`],
  [[], `fun read { val ids=[1,2]; val id=move(ids[1]) }
fun main {}`])

check('place-owner',
  [['box'], `resource class Ticket
class TicketBox(val ticket:Ticket)
fun extract(box:TicketBox):Ticket = move(box.ticket)
fun main {}`],
  [['files'], `resource class File
fun read(files:array<File>):File = move(files[0])
fun main {}`])

check('stored-reference-multiple',
  [['Pair'], `class A(var n:int)
class Pair(val x:A, val y:A)
fun f(a:A,b:A) { val pair = Pair(a,b) }
fun main {}`],
  [['Edge'], `class Box(var size:int)
class Edge(val a:Box,val b:Box,val id:int)
fun make(x:Box,y:Box) { val obj=Edge(y,x,4) }
fun main {}`])

check('stored-reference-provenance',
  [['B'], `class A(var n:int)
class B(val a:A)
fun f(a:A,b:A,c:bool) { val box=B(if(c) a else b) }
fun main {}`],
  [['Edge'], `class Box(var size:int)
class Edge(val id:int,val a:Box)
fun make(x:Box,y:Box) { val obj=Edge(4,if(x.size==1) x else y) }
fun main {}`])

check('use-after-conditional-move',
  [['source'], `fun choose(flag: bool): int {
val source = [42]
if (flag) {
val destination = move(source)
}
source[0]
}
fun main: int = choose(false)`],
  [['data'], `fun read(n:int):int { val data=[1,2]; if(n>1) { val local=move(data) }; data[1] }
fun main:int=read(0)`])

check('use-after-move',
  [['source'], `fun main: int {
val source = [42]
val destination = move(source)
destination[0] + source[0]
}`],
  [['items'], `fun main { val items=[1,2]; val values=move(items); val n=items.size }`])

// A valid source with the wrong result must not get the empty-source advice.
for (const [fileName, source, expected] of [
  ['named', 'class B(var n:int)\nfun read(source:B):borrow(source) B = 1\nfun main {}', 'borrow(source) B'],
  ['explicit', 'class Box(var n:int)\nfun get(item:Box):borrow(item) Box { return false }\nfun main {}', 'borrow(item) Box']
]) {
  const file = dir + '/' + fileName + '.ab'
  writeFileSync(file, source)
  const r = spawnSync(compiler, ['--emit-llvm', file], {encoding:'utf8'})
  assert.equal(r.status, 1)
  assert.ok(r.stderr.includes('declares a result of type `' + expected + '`'), r.stderr)
  assert.doesNotMatch(r.stderr, /needs a named source|^error.*`borrow:/m)
}
