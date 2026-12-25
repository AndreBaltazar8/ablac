import { spawnSync } from 'node:child_process'
import assert from 'node:assert/strict'

// Fixed seed. Generate wire text directly so empty segments, bare names,
// repeated fields and alternate encodings survive to both parsers.
let seed = 0x134abc
function pick(n) {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0
  return Math.floor(seed * n / 2 ** 32)
}
const atoms = ['a', 'b', '3', ' ', '+', '%2B', '%20', '%00', '%26', '%3d', '%25',
  '%0A', 'é', '%C3%A9', '🌍', '%F0%9F%8C%8D', '%61', ';', '#', '/', '~', '*']
function part() {
  return Array.from({ length: pick(6) }, () => atoms[pick(atoms.length)]).join('')
}
function segment() {
  const name = pick(3) ? part() : 'a'
  return pick(4) ? name + '=' + part() + (pick(4) ? '' : '=' + part()) : name
}
const inputs = ['', '&&', 'a=1&&a=2&', 'a+b=%00x', '%26%3D=x=y', '=bare', 'n=%2526']
for (let i = 0; i < 2000; i++) {
  inputs.push(Array.from({ length: pick(12) }, segment).join('&'))
}
function quote(text) {
  return encodeURIComponent(text).replace(/[!'()*]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase())
}
// URLSearchParams preserves malformed escapes and replaces invalid UTF-8.
// Abla deliberately fails the whole result in both cases.
const strict = new Map([
  ['x=%', 'form.invalid_escape'], ['x=%a', 'form.invalid_escape'],
  ['%x9=y', 'form.invalid_escape'], ['ok=yes&x=%FF', 'form.invalid_utf8'],
  ['x=%E2%82', 'form.invalid_utf8'], ['%ED%A0%80=x', 'form.invalid_utf8']
])
inputs.push(...strict.keys())
const { status, stdout, stderr, error } = spawnSync(process.argv[2], [], {
  input: inputs.join('\n') + '\n', encoding: 'utf8', maxBuffer: 8 * 1024 * 1024, timeout: 30000
})
if (error) throw error
assert.equal(status, 0, stderr)
const lines = stdout.split('\n')
assert.equal(lines.length, 2 * inputs.length + 1)
for (const [i, raw] of inputs.entries()) {
  const pairs = [...new URLSearchParams(raw)]
  const expected = strict.get(raw) ?? pairs.map(([k, v]) => quote(k) + '=' + quote(v) + '&').join('')
  assert.equal(lines[2 * i], expected, 'form case ' + i)
  assert.equal(lines[2 * i + 1], expected, 'query case ' + i)
}
console.log('HTTP form and query: %d URLSearchParams cases, %d strict rejections', inputs.length - strict.size, strict.size)
