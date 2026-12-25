// Optional second compiler checks byte-for-byte LLVM on previously accepted inputs.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const compiler = resolve(process.argv[2] || 'build/ablac')
const before = process.argv[3] && resolve(process.argv[3])
const cwd = resolve('build/hidden-template')
mkdirSync(cwd, { recursive: true })
const write = (name, source) => writeFileSync(resolve(cwd, name + '.ab'), source + '\n')
const pick = 'fun pick(x: int, y: int): int = x + y'
const failed = 'fun failed(stage: string, detail: string): int = 0'
const both = 'pick(3, 5) + pick(11)'
const from = name => 'import "' + name + '.ab"'
write('generic', 'fun <T> pick(x: T): T = x\nfun probe(): int = pick(11)')
write('bridge', from('generic'))
write('public', 'export ' + from('generic'))
write('wrapper', from('generic') + '\nfun library(): int = probe()')
write('other', pick)
write('dep', from('bridge') + '\n' + pick)
write('app', from('bridge') + '\n' + pick + '\nfun use(): int = pick(3, 5)')
write('facade', 'export ' + from('app'))
write('regular', 'fun pick(x: int): int = 73')
write('plain', from('regular'))
write('ext', 'fun <T> int.tag(x: T): int = this')
write('exthop', from('ext'))
write('aliaslib', from('generic') + ' as g\nfun libraryValue(): int = g.pick(11)')

function check(name, imports, declaration, expression, expected, flags = [], unchanged = false) {
  const file = name + '.ab'
  write(name, [...imports, declaration, 'fun main(): int = ' + expression].filter(Boolean).join('\n'))
  const result = spawnSync(compiler, ['--diagnostic-format=legacy', 'build', file, '--fast', '--no-cache', '-o', 'program', ...flags],
    { cwd, encoding: 'utf8' })
  const log = result.stderr + result.stdout
  assert.doesNotMatch(log, /__abla_module_/)
  if (typeof expected === 'string') {
    const [diagnostic, position = '2:1'] = expected.split(' ')
    assert.equal(result.status, 1, name + '\n' + log)
    const first = log.match(/error\[E_SEMANTIC\]: (.+)\nsource\[semantic\]:.*\n  --> (.+)/)
    assert.equal(first?.[1], diagnostic, name + '\n' + log)
    assert.equal(first[2], file + ':' + position, log)
    return
  }
  assert.equal(result.status, 0, name + '\n' + log)
  const run = spawnSync('./program', [], { cwd, encoding: 'utf8' })
  assert.equal(run.status, expected, name + '\n' + run.stderr)
  if (unchanged && before) {
    const ir = binary => {
      const out = spawnSync(binary, ['--emit-llvm', file], { cwd, maxBuffer: 64 << 20 })
      assert.equal(out.status, 0, String(out.stderr))
      return out.stdout
    }
    assert(ir(before).equals(ir(compiler)), name + ' LLVM changed')
  }
}

const hidden = [from('bridge')]
const visible = [from('generic')]
const clash = 'generic.overload:pick'
const sum = 'pick(3, 5)'
check('direct', visible, pick, sum, clash)
check('direct1', visible, pick, 'pick(11)', clash)
check('exported', [from('public')], pick, sum, clash)
check('flat', hidden, pick, sum, clash, ['--flat-imports'])
check('warn', hidden, pick, sum, clash, ['--strict-imports=warn'])
check('hidden', hidden, pick, sum, 8)
check('libraryCalls', [from('wrapper')], pick, sum + ' + library()', 19)
check('larger', hidden, pick + '\nfun pick(): int = 0', '0', clash)
check('eager', hidden, pick, sum, 8, ['--strict-imports=error'])
check('unused', hidden, pick, '0', 0)
check('double', hidden, 'fun pick(x: int): int = 42', 'pick(11)', 42)
check('wrong', hidden, pick, 'pick(11)', 'function.arity:pick 3:24')
check('via', [from('facade')], '', 'use() + pick(1, 2)', 11)
for (const module of ['csv', 'fs/result', 'http/form']) {
  check(module.replace('/', '-'), ['import "abla/' + module + '"'], failed, '0', 0)
}
check('csvCalls', ['import "abla/csv"'], failed, 'failed("parse", csvRecord(["a"]))', 0)
check('directResult', ['import "abla/result"'], failed, '0', 'generic.overload:failed')
check('fs', ['import "abla/fs"'], failed, '0', 0, [], true)

for (const reverse of [false, true]) {
  const order = owner => reverse ? [from('generic'), from(owner)] : [from(owner), from('generic')]
  check('client' + reverse, order('dep'), '', both, 19)
  check('siblings' + reverse, order('other'), '', both, 19, [], true)
}
check('combo', [from('other'), from('regular')], '', both, 81, [], true)
check('private', hidden, 'private ' + pick, sum, 8, [], true)
check('alias', [from('generic') + ' as g'], pick, sum + ' + g.pick(11)', 19, [], true)
check('elsewhere', [...hidden, from('aliaslib')], pick, sum + ' + libraryValue()', 19, [], true)
check('qualified', [from('dep'), from('generic') + ' as g'], '', sum + ' + g.pick(11)', 19, [], true)
for (const module of ['bridge', 'generic', 'public']) {
  check('own-' + module, [from(module)], 'fun <U> pick(x: U, y: U): U = y', sum, 5, [], true)
}
check('extbad', [from('exthop')], 'fun int.tag(): int = this + 1', '0', 'generic.overload:tag')
check('extgood', [from('exthop')], 'fun string.tag(): int = 42', '0', 0, [], true)
check('visibleOnly', [from('other'), ...hidden], '', sum, 8, [], true)
check('hiddenOnly', [from('other'), ...hidden], '', 'pick(11)', 'function.arity:pick 3:24')
const noMatch = 'call.overload-no-match:pick(i64) 3:32'
check('ordinary', [from('regular')], pick, both, noMatch)
check('indirect', [from('plain')], pick, both, noMatch)
check('ordinaryFlat', [from('plain')], pick, both, noMatch, ['--flat-imports'])
console.log('hidden template: strict shadows, callers, visible collisions and unchanged controls passed')
