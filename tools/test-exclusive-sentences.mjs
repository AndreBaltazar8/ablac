import {strict as assert} from 'node:assert'
import {mkdirSync, writeFileSync} from 'node:fs'
import {spawnSync} from 'node:child_process'

const compiler = process.argv[2] ?? 'build/ablac'
const dir = 'build/exclusive-sentences'
mkdirSync(dir, {recursive:true})
function check(name, program, owns, extra = false) {
  const file = dir + '/' + name + '.ab'
  writeFileSync(file, program)
  function emit(...args) {
    const r = spawnSync(compiler, [...args, '--emit-llvm', file], {encoding:'utf8'})
    assert.equal(r.status, 1, r.stderr)
    return r.stderr
  }
  const human = emit()
  const legacy = emit('--diagnostic-format=legacy')
  const header = legacy.match(/^error\[E_SEMANTIC\]: (ownership\.borrow-exclusive:.*)$/m)
  assert.ok(header, legacy)
  assert.ok(human.includes('detail: ' + header[1]), human)
  assert.ok(human.includes('`' + name + '` ' + (owns ? 'takes ownership' : 'needs writable access')), human)
  if (!owns) {
    assert.doesNotMatch(human, /ownership\.mutable-borrow:|an `own` parameter/)
    assert.match(legacy, /ownership\.mutable-borrow:/)
    assert.equal(human.match(/^error\[/gm).length, extra ? 2 : 1, human)
    if (extra) assert.match(human, /detail: local.initializer:/)
  }
}
check('grow', 'class B(var n:int)\nfun grow(var b:B) {}\nfun main { val a=B(0); val b=a; grow(b) }', false)
check('fill', 'class Pen(var n:int)\nclass Artist { fun fill(var p:Pen) {} }\nfun main { val ink=Pen(1); val alias=ink; Artist().fill(alias); val bad:int="x" }', false, true)
check('take', 'resource class T\nfun take(own t:T) {}\nfun main { val x=Shared(T()); val a=x.get(); take(a) }', true)
check('save', 'resource class File\nclass Store { fun save(own f:File) {} }\nfun main { val s=Shared(File()); val view=s.get(); Store().save(view) }', true)
