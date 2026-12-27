// Exercise matches separately from matchFull, which must also return capture spans.
import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const [, , runner, file, seed] = process.argv
let state = Number(seed)
const pick = n => (state = (Math.imul(state, 1664525) + 1013904223) >>> 0) % n
const cases = []
function add(pattern, texts, planned) {
  const re = new RegExp('^(?:' + pattern + ')$', 'u')
  for (const text of texts) cases.push({pattern, text, planned, expected: Number(re.test(text))})
}
add('a+b?c*a', ['aa', 'a', 'aaba', 'aca'], 0)
add('[ab]{1,3}b', ['ab', 'abb', 'bb'], 0)
add('[a-z]+[0-9]*_?[A-Z]{2,4}', ['ab1_CD', 'zAB', 'zA', 'zABCDE', 'zABCD'], 1)
add('(a+)(b*)', ['a', 'ab', 'abbb', 'b'], 1)
add('a*?b{2,}c?', ['bb', 'aabbc', 'aab', 'abbcc'], 1)
add('[A-Z_a-z0-9]+:[0-9]?', ['a_B7:', '_:8', '0:88', 'a:b'], 1)
add('a{0}a{2}a', ['aa', 'aaa', 'aaaa'], 1)
add('[\\x00-\\x7f]{256,257}', [255, 256, 257, 258].map(n => '\0'.repeat(n)), 1)
for (const p of ['[^a]+', '.', 'a|b', '^a', 'é+', '[a-ÿ]', '\\D', '[\\S]'])
  add(p, ['', 'a', 'b', 'é', '🙂', '\n'], 0)

// Generate a witness first. Most cases are one edit from a match, including
// deletions right at a boundary and insertions outside the ASCII alphabet.
const atoms = [['a','a'], ['[ab]','ab'], ['[c-f]','cdef'], ['[0-9]','03'], ['[_Z]','_Z'], ['-','-'], ['[b-d]','bcd']]
const counts = [['',1,1], ['?',0,1], ['+',1,5], ['*',0,4], ['{2,4}',2,4], ['{0,3}',0,3], ['{3}',3,3]]
for (let n = 0; n < 1800; ++n) {
  let p = '', s = ''
  const steps = 1 + pick(6)
  for (let j = 0; j < steps; ++j) {
    const [atom, chars] = atoms[pick(atoms.length)]
    const [count, min, max] = counts[pick(counts.length)]
    p += atom + count
    s += chars[pick(chars.length)].repeat(min + pick(max - min + 1))
  }
  const i = pick(s.length + 1)
  add(p, [s, s.slice(0, -1), s + '!', s.slice(0, i) + 'é' + s.slice(i), s.slice(0, i) + 'a' + s.slice(i + 1)])
}

const hex = s => Buffer.from(s).toString('hex')
writeFileSync(file, cases.map(c => hex(c.pattern) + ' ' + hex(c.text)).join('\n'))
const rows = execFileSync(runner, ['whole', file], {encoding:'utf8'}).trim().split('\n')
assert.equal(rows.length, cases.length)
let hits = 0
for (const [i, c] of cases.entries()) {
  const [planned, actual, vm] = rows[i].split(' ').map(Number)
  const why = JSON.stringify(c)
  assert.equal(actual, vm, why)
  assert.equal(actual, c.expected, why)
  if (c.planned !== undefined) assert.equal(planned, c.planned, why)
  hits += planned
}
console.log('regex whole:', hits, 'planned of', cases.length, 'checked against the VM and Node')
