// Exercise the failing token boundaries and compile the suggested alternatives.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdirSync, writeFileSync} from 'node:fs'
import {resolve} from 'node:path'

const compiler = resolve(process.argv[2] ?? 'build/ablac')
const cwd = resolve('build/first-hour')
mkdirSync(cwd, {recursive:true})
function check(source, expected, count) {
  writeFileSync(cwd + '/main.ab', source + '\n')
  const r = spawnSync(compiler, ['--emit-llvm', 'main.ab'], {cwd, encoding:'utf8', stdio:['ignore','ignore','pipe']})
  const log = r.stderr
  assert.equal(r.status, expected ? 1 : 0, source + '\n' + log)
  if (expected) assert.ok(log.includes(expected), source + '\n' + log)
  if (count !== undefined) assert.equal(log.match(/^error\[/gm)?.length, count, log)
  return log
}
const main = body => 'fun main { ' + body + ' }'
for (const [body, hint] of [
  ['total := 3', 'for a new binding'], ['println!("yes")', 'without `!`'],
  ['if (true) {} elif (false) {}', 'instead of `elif`'],
  ['val n = true ? 1 : 0', 'condition first'], ['val n = 1 if true else 0', 'condition first'],
  ['val n = true and false', 'logical AND'], ['val n = true or false', 'logical OR'],
  ['val n = not false', 'logical negation'], ['throw new Exception("oops")', 'recoverable errors'],
  ['val s = true ? "x" : "y"', 'condition first'], ['val s = x if ok(x) else y', 'condition first'],
  ['print!("hi")', 'without `!`'], ['Ticket t = make()', 'put the type after the name'],
  ['int number = 1', 'put the type after the name'],
  ['val x = 1 other = 2', 'after statement']
]) check(main(body), hint)
check(`import "abla/io"
import "abla/result"
fun fail(): Result<int> = failed<int>("bad", "failed")
fun main {
    val and = true
    val or = false
    val elif = 2
    val not = 3
    val throw = 4
    val n: int = 1
    var m = 2
    val result = if (true) 1 else 0
    if (true && false) {} else if (true || !false) { println("hello") }
    val r = fail()
    when (r) { is Ok<int> -> println("ok"); is Err<int> -> println(r.error.message) }
}`)

check(main('val ok = 1 === 1'), 'Abla has no `===`. Use `==`.', 1)
check(main('val ok = 1 !== 2'), 'Abla has no `!==`. Use `!=`.', 1)
check(main('val same = 1 == 1; val different = 1 != 2'))

for (const line of ['import { println } from "abla/io"', 'from abla.io import println',
  'import abla.io.*', 'import ( "abla/io" )', 'use abla::io::println;']) {
  check(line + '\nfun main {}', 'import "abla/io"')
}
const provider = check('import (missing())\nfun main {}', 'ImportSource')
assert.ok(!provider.includes('quoted module path'))
check('func twice(n int) int { return n * 2 }\nfun main {}', 'fun twice(n: int): int')
check('import "abla/io"\nfun twice(n: int): int = n * 2\nfun main { println("hello") }')

for (const header of ['for (i = 0; i < 3; i++)', 'for (int i = 0; i < limit(3); i++)',
  'for i := 0; i < 3; i++', 'for i in range(3):']) {
  check(main(header + ' { val x = 1 }'), 'for (i in 0 until 3)', 1)
  const log = check(main(header + ' { let x = 1 }'), 'for (i in 0 until 3)', 2)
  assert.ok(log.includes('instead of `let`'), log)
}
check(main('for (i in 0 until 3) { }'))
check(main('for i in range(3):\n    println(i)'), 'for (i in 0 until 3)', 1)

for (const name of ['nil', 'None', 'undefined', 'True', 'False']) {
  const hint = name === 'True' || name === 'False' ? 'boolean literals' : 'nullable type'
  check(main('val x = ' + name), hint, 1)
  check(main('val ' + name + ' = 1; val x = ' + name))
  const log = check('fun other(' + name + ': int) {}\n' + main('val x = ' + name), 'visible here')
  assert.ok(!log.includes(hint), log)
}
for (const [source, hint] of [['Some(1)', 'holds a value directly'], ['len("x")', 'for bytes'],
  ['console.log("hi")', 'println("hello")'], ['fmt.Println("hi")', 'println("hello")'],
  ['"3".parse()', 'parseInt()']]) check(main('val x = ' + source), hint)
check(main('val values: int[] = [1, 2]'), 'Write this array type')
check(`import "abla/io"
import "abla/integer"
import "abla/text"
fun main {
    val n: int? = 3
    val absent: int? = null
    val values: array<int> = [1, 2]
    val length = "x".size
    val points = "é".codePointCount()
    val count = values.size
    val yes = true
    val no = false
    val number = "3".parseInt()
    println("hello")
}`)
const alias = check('import "abla/io" as console\nfun main { console.log("hi") }', 'error[')
assert.ok(!alias.includes('println("hello")'), alias)
for (const [name, expr, hint] of [
  ['Some', 'Some(3)', 'holds a value directly'], ['len', 'len("x")', 'for bytes'],
  ['console', 'console.log("hi")', 'println("hello")'], ['fmt', 'fmt.Println("hi")', 'println("hello")'],
  ['parse', '"3".parse()', 'parseInt()']
]) {
  const log = check('fun other() { val ' + name + ' = 1 }\n' + main('val x = ' + expr), 'error[')
  assert.ok(!log.includes(hint), log)
}
check(`class Printer {
    fun log(s: string) {}
    fun Println(s: string) {}
}
fun Some(n: int): int = n
fun len(s: string): int = s.size
fun string.parse(): int = this.size
fun main {
    val fmt = Printer()
    val console = fmt
    fmt.Println("ok")
    console.log("ok")
    val n = Some(len("x")) + "x".parse()
}`)

// A rejected name is still a binding for recovery. A later use is
// not an attempt to start a task, thread or generator.
for (const word of ['task', 'thread', 'generator']) {
  for (const source of [
    main(`for (${word} in [1]) { if (${word} == 1) println(${word}) }`),
    main(`val ${word} = 1; println(${word})`),
    `fun f(${word}: int): int = ${word} + 1\nfun main {}`,
    main(`val a = [1].mapped { ${word} -> ${word} + 1 }`),
    `class R(val ${word}: int)\nfun main { val r = R(1); println(r.${word}) }`
  ]) check(source, '`' + word + '` is a reserved word', 1)
}
check(main('val task = 1; println(task); val thread = 2; println(thread)'), 'reserved word', 2)
check(main('for (task in [1]) { println(task) }; task'), 'expected a block after', 2)
check(main('val task = 1; val pending = task { task + 2 }'), 'reserved word', 1)
check('val thread = 1\nfun main { println(thread) }', 'reserved word', 1)
check(main('val a = [1].mapped { task: int -> task + 1 }'), 'reserved word', 1)
check('class R(val task: int)\nfun f(r: R?): int? = r?.task\nfun main {}', 'reserved word', 1)
check('class R { val task: int by lazy { 1 } }\nfun main { println(R().task) }', 'reserved word', 1)
