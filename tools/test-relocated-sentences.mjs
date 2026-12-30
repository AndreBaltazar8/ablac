// Display sentences survive both kinds of location change. Keep the
// canonical error and its places available to consumers of legacy output.
import {strict as assert} from 'node:assert'
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs'
import {spawnSync} from 'node:child_process'

const compiler = process.argv[2] ?? 'build/ablac'
const dir = 'build/relocated-sentences'
mkdirSync(dir, {recursive:true})
function check(name, source, code, sentence) {
  const file = dir + '/' + name + '.ab'
  writeFileSync(file, source)
  function emit(...args) {
    const r = spawnSync(compiler, [...args, '--emit-llvm', file], {encoding:'utf8'})
    assert.equal(r.status, 1, r.stderr)
    return r.stderr
  }
  const legacy = emit('--diagnostic-format=legacy')
  const human = emit()
  const places = text => text.match(/^(?:source\[|  --> |note: |LLVM compilation|Build failed).*$/gm)?.map(line => line.replace(/^LLVM compilation/, 'Build'))
  assert.deepEqual(places(human), places(legacy))
  const raw = legacy.split('\n').find(line => line.includes(']: ' + code))
  assert.ok(raw, legacy)
  const detail = 'detail: ' + raw.slice(raw.indexOf(']: ') + 3)
  const block = human.split(/^error\[/m).find(b => b.includes(detail) &&
    /source\[(?:generic-helper|generated-origin)\]/.test(b))
  assert.ok(block, human)
  assert.match(block.split('\n')[0], sentence)
  assert.doesNotMatch(block.split('\n')[0], /__abla_/)
}
for (const [param, operation] of [['items','truncate(0)'], ['queue','clear()']]) {
  check(param, `resource class File
fun <T> reset(${param}:array<T>) { ${param}.${operation} }
fun main { val handles = [File()]; reset(handles) }
`, 'ownership.borrow-mutation:', new RegExp(param + '.*borrowed for reading'))
}
const generated = readFileSync('tests/cases/modules/invalid-generated-ast-semantic.ab','utf8')
check('number', generated, 'function.result:', /generated function must return .int.*string/)
check('text', generated.replace('compilerFindType("int")', 'compilerFindType("string")')
  .replace('syntaxString("not an integer")', 'syntaxInteger(3)'), 'function.result:', /generated function must return .string.*int/)
