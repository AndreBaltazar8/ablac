// Compare the display with the same invocation's canonical records, including
// two errors at one span and the two different interpretations of ??.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'

const compiler = process.argv[2] ?? 'build/ablac'
const dir = 'build/more-sentences'
mkdirSync(dir, { recursive: true })
const map = 'fun main {\n    val m: Map<string, int> = Map()\n    '
const result = 'import "abla/result"\nfun get(): Result<int> = Ok<int>(1)\n'
const update = 'A map is updated with @m.set("key", 1)@.'
const handle = 'Use @when@ to handle the @Result@ here, or move this call into a helper that returns a @Result@.'
const cases = [
  ['when.non-exhaustive', 'enum Button { Sm, Md }\nfun f(b: Button): int = when (b) { Button.Sm -> 1 }', 'This @when@ on @Button@ is missing @Button.Md@.', 'no arm for Md'],
  ['when.non-exhaustive', 'enum Light { A, B, C, D, E, F }\nfun f(x: Light?): int = when (x) { Light.A -> 2 }',
    'This @when@ on @Light?@ is missing @Light.B@, @Light.C@, @Light.D@ and 3 more.', 'no arm for B, C, D, E, F'],
  ['when.non-exhaustive', 'fun f(x:bool):int = when (x) { true -> 0 }', 'This @when@ on @bool@ is missing @false@.'],
  ['when.non-exhaustive', 'enum E { A }\nfun f(x:E?):int = when (x) { E.A -> 0 }', 'This @when@ on @E?@ is missing @null@.'],
  ['function.arity', 'fun twice(const n:int,x:int):int=x*n\nfun main:int=twice(2)',
    '@twice@ expects 2 arguments, but this call supplies 1.'],
  ['function.arity', 'fun plus(const n:int,const b:bool,v:int):int=if (b) n+v else v\nfun main:int=plus(-1,false,1,2)',
    '@plus@ expects 3 arguments, but this call supplies 4.'],
  ['function.arity', 'fun <T> read(item:T):T=item\nfun main {read<int>()}',
    '@read@ expects one argument, but this call supplies none.'],
  ['function.argument', 'fun twice(const n:int,x:int):int=x*n\nfun main:int=twice(2,"oops")',
    'Argument 2 to @twice@ must be @int@, but this value is @string@.', 'parseInt'],
  ['function.argument', 'fun sum(x:int,const n:int,y:int):int=x+n+y\nfun main:int=sum(1,2,"oops")',
    'Argument 3 to @sum@ must be @int@, but this value is @string@.', 'parseInt'],
  ['mutex.with.callback-mode', 'resource class Box(var n:int)\nfun main { val m = Mutex(Box(2))\n m.with { a -> a.n } }',
    'The callback to @Mutex.with@ must borrow the value held by the mutex for changes. Write @{ var a -> … }@.'],
  ['mutex.with.callback-mode', 'resource class Count(var n:int)\nfun read(c: Count):int=c.n\nfun main:int { val m=Mutex(Count(1))\n m.with(read) }',
    'The callback to @Mutex.with@ must borrow the value held by the mutex for changes. Declare the callback parameter as @var item: Count@.'],
  ['type.constructor-argument', 'fun main: int = int("12")', "@int(…)@ can't convert a @string@.", 'parseInt'],
  ['main.parameters', 'fun main(x: int): int = x', '@main@ takes no parameters.', 'processArgument'],
  ['index.assign-value', 'fun main { val x = [1]\nx[0] = "a" }', 'This array holds @int@ values, but the value assigned here is @string@.'],
  ['method.result', 'class A { fun f(): int = "x" }', '@A.f@ must return @int@, but its result is @string@.'],
  ['local.shadows-parameter', 'fun f(x: int): int { val x = 1\nx }', '@x@ is already a parameter. Choose another name for this local variable.'],
  ['lambda.parameter-type', 'fun main { val f = { y -> y } }', 'The type of the lambda parameter @y@ cannot be inferred.'],
  ['call.overload-no-match', 'fun pick(x: int): int = x\nfun pick(x: bool): int = 0\nfun main: int = pick("hello")', 'No overload of @pick@ accepts a @string@ argument.'],
  ['name.private', 'import "abla/uuid"\nfun main: int { var id = Uuid()\nid.uuidBytes = "bad"\nid.toBytes().size }', '@Uuid.uuidBytes@ is private to the module that declares it.'],
  ['map.member', map + 'm.bad() }', '@Map<string, int>@ has no method called @bad@.'],
  ['map.member', 'class Point(val x: int)\nfun main { val m: Map<string, Point> = Map()\nm.getOrDefault("a", Point(0)) }', '@Map<string, Point>@ has no method called @getOrDefault@.', 'abla/map'],
  ['unary.boolean', 'fun main { val a = !1 }', '@!@ needs a @bool@, but this value is @int@.'],
  ['global.type', 'val x: int = "a"\nfun main {}', '@x@ is declared as @int@, but its initial value is @string@.'],
  ['global.immutable', 'val answer = 41\nfun main { answer = 42 }', '@answer@ was declared with @val@ and cannot be reassigned.'],
  ['result.propagate-subject', result + 'fun first(xs: array<int>): Result<int> { val a = xs.first() ?? return\nOk<int>(a) }', '@?? return@ needs a @Result@ on its left, but this value is @int?@.'],
  ['result.propagate-type', result + 'fun main: int = get() ?? 0', '@??@ cannot supply a default for a @Result<int>@.'],
  ['result.propagate-type', result + 'fun main: int = get() ?? return', handle, 'Only a function returning'],
  ['result.propagate-type', result + 'fun main: int { val x = get() ?? return 1\nx }', handle, 'Only a function returning'],
  ['local.uninitialized-val', 'fun main { val x: int\nreturn }', '@x@ is declared with @val@, so it needs a value here.'],
  ['local.uninitialized-type', 'fun main { var x\nreturn }', 'Declare a type for @x@ or give it an initial value.'],
  ['range.bound-type', 'fun main { for (i in 1..true) {} }', 'The end of this range must be @int@, but it is @bool@.'],
  ['enum.variant', 'enum A { X, Y }\nfun main: int = A.Z', '@A@ has no variant called @Z@.'],
  ['generic.bound', 'import "abla/order"\nfun <T: Ordered> largest(a: T, b: T): T = if (a > b) a else b\nfun main { largest(true, false) }', '@largest@ requires @T@ to implement @Ordered@, but @bool@ does not.', 'Use a type that implements'],
  ['map.get.key', map + 'm.get(1) }', 'This map has @string@ keys, but @get@ received an @int@.'],
  ['map.set.value', map + 'm.set("a", true) }', 'This map holds @int@ values, but the value passed to @set@ is @bool@.'],
  ['index.assign-index', 'fun main { val x = [1]\nx[true] = 2 }', 'An array index must be @int@, but this index is @bool@.'],
  ['map.set.key', map + 'm.set(1, 1) }', 'This map has @string@ keys, but @set@ received an @int@.'],
  ['map.key-type', 'fun main { val m = Map()\nm.set(true, 1) }', 'A map key must be @string@, @int@ or an enum, but this key is @bool@.'],
  ['unary.numeric', 'fun main { val x = -true }', 'Unary @-@ needs a number, but this value is @bool@.'],
  ['index.assign-index', map + 'm["key"] = 1 }', update],
]
function emit(file, legacy) {
  const r = spawnSync(compiler, [...(legacy ? ['--diagnostic-format=legacy'] : []), '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] })
  assert.equal(r.status, 1, file + '\n' + r.stderr)
  return r.stderr
}
for (const [i, [code, source, sentence, help]] of cases.entries()) {
  const file = dir + '/case' + i + '.ab'
  writeFileSync(file, source + '\n')
  const human = emit(file, false)
  const legacy = emit(file, true)
  assert.doesNotMatch(human, /^help: .*__abla_const_/m)
  const headers = legacy.match(/^error\[E_SEMANTIC\]: .*$/gm) ?? []
  assert.ok(headers[0]?.startsWith('error[E_SEMANTIC]: ' + code), legacy)
  if (sentence === update) {
    assert.equal(headers.length, 2, legacy)
    assert.deepEqual(human.match(/^detail: .*$/gm), ['detail: ' + code], human)
    assert.ok(human.includes('1 total error'), human)
    assert.deepEqual(human.match(/^error\[E_SEMANTIC\]: .*$/gm),
      ['error[E_SEMANTIC]: ' + update.replaceAll('@', String.fromCharCode(96))], human)
    assert.equal(human.match(/^  --> .*$/m)?.[0], legacy.match(/^  --> .*$/m)?.[0])
    continue
  }
  assert.deepEqual(human.match(/^detail: .*$/gm), headers.map(h => h.replace('error[E_SEMANTIC]: ', 'detail: ')), human)
  // (The summary starts with `Build failed`, and with `LLVM compilation failed` in the legacy form.)
  const places = text => text.match(/^(?:source\[|  --> |note: |LLVM compilation|Build failed).*$/gm)?.map(line => line.replace(/^LLVM compilation/, 'Build'))
  if (code === 'when.non-exhaustive') {
    // All four fixtures end in a single-digit arm. Pin the historical
    // location there and the human location at the start of the when.
    const expected = places(legacy)
    const last = source.lastIndexOf(' -> ') + 4
    const start = source.indexOf('when (')
    const position = offset => {
      const lines = source.slice(0, offset).split('\n')
      return lines.length + ':' + (lines.at(-1).length + 1)
    }
    assert.ok(expected[0].endsWith(':' + last + ':' + (last + 1)), legacy)
    assert.ok(expected[1].endsWith(':' + position(last)), legacy)
    expected[0] = expected[0].replace(/:\d+:\d+$/, ':' + start + ':' + (start + 1))
    expected[1] = expected[1].replace(/:\d+:\d+$/, ':' + position(start))
    assert.deepEqual(places(human), expected)
  } else assert.deepEqual(places(human), places(legacy))
  assert.deepEqual(human.match(/^error\[E_SEMANTIC\]: .*$/gm),
    Array(1).fill('error[E_SEMANTIC]: ' + sentence.replaceAll('@', String.fromCharCode(96))), human)
  if (help) assert.ok(human.split('\n').some(line => line.startsWith('help: ') && line.includes(help)), human)
}
// Concrete copies follow their template. Only the human view can fold
// an identical failure back into the original at the same source span.
function copies(name, source, total, kept) {
  const file = dir + '/const-' + name + '.ab'
  writeFileSync(file, source + '\n')
  const legacy = emit(file, true)
  const human = emit(file, false)
  const headers = legacy.match(/^error\[E_SEMANTIC\]: .*$/gm)
  assert.equal(headers.length, total, legacy)
  assert.ok(legacy.includes(total + ' semantic, 0 IR, ' + total + ' total error'), legacy)
  assert.match(legacy, /^context\[generic-instance\]: .*__abla_const_/m)
  assert.equal(human.match(/^error\[/gm)?.length, kept, human)
  assert.ok(human.includes(kept + ' semantic, 0 IR, ' + kept + ' total error'), human)
  assert.deepEqual(human.match(/^detail: .*$/gm), headers.slice(0, kept).map(h => h.replace('error[E_SEMANTIC]: ', 'detail: ')))
  assert.deepEqual(human.match(/^source\[semantic\].*$/gm), legacy.match(/^source\[semantic\].*$/gm).slice(0, kept))
  assert.doesNotMatch(human, /^(?:error\[|help:|context\[).*__abla_const_/m)
  return human
}
const same = copies('same', 'fun times(const n:int,x:int):int="oops"\nfun main:int=times(2,1)', 2, 1)
assert.ok(same.includes('`times` must return `int`, but its result is `string`.'), same)
assert.doesNotMatch(same, /^context\[/m)
const twice = copies('twice', 'fun check(const n:int):int { return "a" }\n' +
  'fun main {check(2)\ncheck(4)\nabsent}', 4, 2)
assert.ok(twice.includes('No value called `absent`'), twice)
copies('missing', 'fun check(const n:int):int = absent\nfun main:int=check(1)', 2, 1)
const moved = copies('moved', 'fun check(const n:int):int = if(n==2) "a" else "b"\nfun main:int=check(2)', 2, 2)
assert.ok(moved.includes('check with n = 2'), moved)
const different = copies('different', 'fun check(const n:int,const b:bool):int {\n' +
  ' val x=if (b) "a" else 1.5\n return x\n}\nfun main {check(-2,true)\ncheck(1,false)}', 3, 3)
const blocks = different.split(/^error\[/m)
assert.ok(blocks[2].includes('`string`') && blocks[2].includes('check with n = -2, b = true'), different)
assert.ok(blocks[3].includes('`f64`') && blocks[3].includes('check with n = 1, b = false'), different)
console.log('diagnostic sentences: ' + cases.length + ' examples, including map writes and Result defaults')
