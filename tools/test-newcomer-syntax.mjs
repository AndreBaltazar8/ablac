// One primary error per typo. Keep the legacy headline and the human
// position separate because recovery can move the diagnostic to the typo.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'

const compiler = process.argv[2] ?? 'build/ablac'
const dir = 'build/newcomer-syntax'
mkdirSync(dir, { recursive: true })
const cases = [
  ["fun main {\n    if (true { }\n}", "2:14", "Close the `if` condition", "error[E_PARSE_TRAILING_LAMBDA_TARGET]: trailing lambda requires a callable target"],
  ["fn main() {}", "1:1", "Replace `fn`", "error[E_PARSE_TOP_LEVEL_DECLARATION]: expected a top-level declaration or compile expression"],
  ["func main() {}", "1:1", "Start a function", "error[E_PARSE_TOP_LEVEL_DECLARATION]: expected a top-level declaration or compile expression"],
  ["function main() {}", "1:1", "use `fun`", "error[E_PARSE_TOP_LEVEL_DECLARATION]: a function starts with `fun`"],
  ["def main():\n    pass", "1:1", "A function starts", "error[E_PARSE_TOP_LEVEL_DECLARATION]: a function starts with `fun`"],
  ["fun main {\n    let mut x = 2\n}", "2:5", "Replace `let mut`", "error[E_PARSE_BINDING_KEYWORD]: a binding starts with `val` or `var`"],
  ["fun main():\n    println(\"hi\")", "1:11", "introduces the function", "error[E_PARSE_MISSING_BODY]: the function `main` has no body"],
  ["fun main {\n    if (true and false) {}\n}", "2:14", "Replace `and`", "error[E_PARSE_EXPECTED_TOKEN]: expected token `)`, found `identifier`"],
  ["fun main {\n    if (true or false) {}\n}", "2:14", "Replace `or`", "error[E_PARSE_EXPECTED_TOKEN]: expected token `)`, found `identifier`"],
  ["fun main {\n    if (not true) {}\n}", "2:9", "Replace `not`", "error[E_PARSE_EXPECTED_TOKEN]: expected token `)`, found `true`"],
  ["fun main {\n    if (true): println(\"ok\")\n}", "2:14", "put the body", "error[E_PARSE_EXPRESSION]: expected an expression, found `:`"],
  ["fun main {\n    while true:\n    break\n}", "2:11", "parentheses around", "error[E_PARSE_EXPECTED_TOKEN]: expected token `(`, found `true`"],
  ["fun main {\n    if true:\n    println(\"ok\")\n}", "2:8", "parentheses around", "error[E_PARSE_EXPECTED_TOKEN]: expected token `(`, found `true`"],
  ["fun main {\n    if true { }\n}", "2:8", "parentheses around", "error[E_PARSE_EXPECTED_TOKEN]: expected token `(`, found `true`"],
  ["fun main {\n    if (true) {} elif (false) {}\n}", "2:18", "Write `else if`", "error[E_PARSE_STATEMENT_SEPARATOR]: expected a newline, `;`, or `}` after statement"],
  ["fun main {\n    if (true) {} elseif (false) {}\n}", "2:18", "Write `else if`", "error[E_PARSE_STATEMENT_SEPARATOR]: expected a newline, `;`, or `}` after statement"],
  ["fun main {\n    for (x of [1]) {}\n}", "2:12", "Replace `of`", "error[E_PARSE_EXPECTED_TOKEN]: expected token `in`, found `identifier`"],
  ["fun main {\n    for (i := 0; i < 3; i++) {}\n}", "2:12", "A `for` loop", "error[E_PARSE_EXPECTED_TOKEN]: expected token `in`, found `:`"],
  ["fun main {\n    var x = 1\nval y = x++\n}", "3:10", "old value", "error[E_PARSE_EXPRESSION]: expected an expression, found `newline`"],
  ["fun main {\n    val f = (x) => x + 1\n}", "2:18", "inside braces", "error[E_PARSE_EXPRESSION]: expected an expression, found `>`"],
  ["fun main {\n    val f = |x| x + 1\n}", "2:13", "inside braces", "error[E_PARSE_EXPRESSION]: expected an expression, found `|`"],
  ["fun main {\n    val x = when (1) { 1 => 2 }\n}", "2:26", "Replace `=>`", "error[E_PARSE_EXPRESSION]: expected an expression, found `>`"],
  ["fun main {\n    println(,1)\n}", "2:13", "extra comma", "error[E_PARSE_EXPRESSION]: expected an expression, found `,`"],
  ["fun main {\n    println(\"hi\",, \"you\")\n}", "2:18", "extra comma", "error[E_PARSE_EXPRESSION]: expected an expression, found `,`"],
  ["fun main {\n    val a = [1,,2]\n}", "2:16", "extra comma", "error[E_PARSE_EXPRESSION]: expected an expression, found `,`"],
  ["fun add(x: int,, y: int): int = x + y", "1:16", "extra comma", "error[E_PARSE_EXPECTED_TOKEN]: expected token `identifier`, found `,`"],
  ["fun f(int x): int = x", "1:7", "`x: int`", "error[E_PARSE_PARAMETER_COLON]: missing `:` after parameter name"],
  ["fun id<T>(x: T): T = x", "1:7", "before the function name", "error[E_PARSE_EXTENSION_RECEIVER]: expected `.` and the method name after the extension's receiver type `id<T>`"],
  ["fun id[T](x: T): T = x", "1:7", "before the function name", "error[E_PARSE_MISSING_BODY]: the function `id` has no body"],
  ["fun main() println(\"hi\")", "1:12", "outside the function body", "error[E_PARSE_MISSING_BODY]: the function `main` has no body"],
  ["fun main {\n    println(\"hi\"))\n}", "2:18", "extra `)`", "error[E_PARSE_STATEMENT_SEPARATOR]: expected a newline, `;`, or `}` after statement"],
  ["fun main {} }", "1:13", "extra `}`", "error[E_PARSE_TOP_LEVEL_DECLARATION]: expected a top-level declaration or compile expression"],
  ["fun main {\n    val x int = 1\n}", "2:11", "binding's name", "error[E_PARSE_STATEMENT_SEPARATOR]: expected a newline, `;`, or `}` after statement"],
  ["fun f() -> int { 1 }", "1:9", "Replace `->`", "error[E_PARSE_MISSING_BODY]: the function `f` has no body"],
  ["fun f: int { return: 1 }", "1:20", "Remove `:`", "error[E_PARSE_EXPRESSION]: expected an expression, found `:`"],
  ["fun main {\n    val a: array<int = [1]\n}", "2:17", "closing `>`", "error[E_PARSE_EXPECTED_TOKEN]: missing `}` for this `{`"],
  ["fun main {\n    val a: Map<string int> = Map()\n}", "2:30", "Separate them", "error[E_SEMANTIC]: local.initializer:a"],
  ["fun main {\n    val a: array[int] = [1]\n}", "2:26", "angle brackets", "error[E_SEMANTIC]: local.initializer:a"],
  ["fun main {\n    val x: = 1\n}", "2:14", "missing after", "error[E_SEMANTIC]: local.initializer:x"]
]
function check(file, format, status) {
  const result = spawnSync(compiler, ['--diagnostic-format=' + format, 'check', '--offline', file], {encoding: 'utf8'})
  assert.ifError(result.error)
  assert.equal(result.status, status, file + '\n' + result.stderr)
  return result.stderr
}
for (const [index, [source, place, repair, original]] of cases.entries()) {
  const file = dir + '/' + index + '.ab'
  writeFileSync(file, source + '\n')
  const human = check(file, 'human', 1)
  assert.equal(human.match(/^error\[/gm)?.length, 1, source + '\n' + human)
  assert.ok(human.includes('--> ' + file + ':' + place + '\n'), human)
  assert.ok(human.includes(repair), human)
  const legacy = check(file, 'legacy', 1)
  assert.equal(legacy.split('\n')[0], original, legacy)
}

// The suggested types are themselves valid. A broken declaration after
// a rejected body must still get its own diagnostic.
for (const [written, expected] of [['float', 'f64'], ['double', 'f64'], ['boolean', 'bool'], ['String', 'string'], ['number', 'int']]) {
  const file = dir + '/' + written + '.ab'
  writeFileSync(file, 'fun f(' + written + ' x) {}\n')
  const human = check(file, 'human', 1)
  assert.ok(human.includes('Write `x: ' + expected + '`.'), human)
  writeFileSync(file, 'fun f(x: ' + expected + ') {}\nfun main {}\n')
  check(file, 'human', 0)
}
for (const keyword of ['const', 'let', 'var']) {
  const file = dir + '/' + keyword + '.ab'
  writeFileSync(file, 'fun main { for (' + keyword + ' x of xs) {} }\n')
  const human = check(file, 'human', 1)
  assert.equal(human.match(/^error\[/gm)?.length, 1, human)
  assert.ok(human.includes('for (x in xs)'), human)
}
for (const [name, source] of [
  ['func', 'func add(a int, b int) int {\n    if a > 0 {\n        return a + b\n    }\n    return b\n}'],
  ['def', 'def main():\n    print("hello")\n\n    if ok:\n        print("bye")'],
  ['tabs', 'def run(x):\n\tprint(x)\n\tprint(x)']
]) {
  const file = dir + '/' + name + '.ab'
  writeFileSync(file, source + '\nfun broken() -> int { 1 }\n')
  const human = check(file, 'human', 1)
  assert.equal(human.match(/^error\[/gm)?.length, 2, human)
  assert.ok(human.includes('Replace `->`'), human)
}

const valid = dir + '/valid.ab'
writeFileSync(valid, `fun fn(and: bool, or: bool): bool = and && or
fun main: int {
    val not = fn(true, false)
    val xs = [1]
    for (let in xs) {}
    for (const in xs) {}
    for (of in xs) {}
    val x = 1; val y = ++x
    if (not) 0 else y
}
`)
check(valid, 'human', 0)
check(valid, 'legacy', 0)
console.log('newcomer syntax: ' + cases.length + ' repairs, positions and legacy headlines, plus valid names')
