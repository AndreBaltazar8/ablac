import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const base = process.argv[2]
const wasm = readFileSync(base + '.wasm')
const types = readFileSync(base + ".d.ts", "utf8")
assert.ok(types.includes('"badge"(name: string, score: number | bigint): string;'))
const source = readFileSync(base + '.js', 'utf8')
// Exercise the real view helper with a signed address, without allocating 2 GiB.
writeFileSync(base + '.mjs', source + '\nexport { view };\n')
const { load, view } = await import(pathToFileURL(base + '.mjs'))
const original = globalThis.Uint8Array
try {
  globalThis.Uint8Array = class {
    constructor(buffer, p, n) { assert.equal(p, 0x80000001); assert.equal(n, 0xffffffff) }
  }
  view({}, -2147483647, -1)
} finally { globalThis.Uint8Array = original }

// Count actual guest allocations and releases, including exceptional paths.
const instantiate = WebAssembly.instantiate
let inputs = 0, releases = 0, calls = 0, corrupt = false
WebAssembly.instantiate = async (...args) => {
  const { instance: { exports: w } } = await instantiate(...args)
  return { instance: { exports: {
    ...w,
    abla_js_alloc(n) { inputs++; return w.abla_js_alloc(n) },
    abla_js_free(p) { inputs--; w.abla_js_free(p) },
    abla_owned_bytes_data(h) {
      const p = w.abla_owned_bytes_data(h)
      if (corrupt) new Uint8Array(w.memory.buffer)[p >>> 0] = 255
      return p
    },
    abla_owned_bytes_release(h) { releases++; w.abla_owned_bytes_release(h) },
    class(n) { calls++; return w.class(n) }
  } } }
}
const api = await load(wasm)
WebAssembly.instantiate = instantiate
assert.equal(api.badge('Zoë', 41), 'Zoë: 41')
assert.equal(api.load('\ufeffa\0', '🎈\ud800'), '\ufeffa\0🎈�')
assert.equal(api.load('', ''), '')
assert.equal(api.load('x', 'y'.repeat(2000000)), 'x' + 'y'.repeat(2000000))
// The guest keeps its own copy after the wrapper frees the staged input.
for (const text of ['one', 'two', '', 'y'.repeat(200)]) api.save(text)
assert.deepEqual([0, 1, 2, 3].map(i => api.saved(i)), ['one', 'two', '', 'y'.repeat(200)])
assert.equal(api.flag(false), true)
assert.equal(api.weight(1.25), 1.25)
assert.equal(api.narrow(4294967295), 4294967295)
assert.equal(api.unsigned(2n ** 64n - 1n), 2n ** 64n - 1n)
assert.equal(api.class(-(2n ** 63n)), -(2n ** 63n))
assert.equal(api.class(9007199254740991n), 9007199254740991)
assert.equal(api.class(9007199254740993n), 9007199254740993n)
assert.throws(() => api.flag(1), TypeError)
assert.throws(() => api.class(1.5), TypeError)
assert.throws(() => api.class(2 ** 53), RangeError)
assert.throws(() => api.class(2n ** 63n), RangeError)
assert.throws(() => api.unsigned(-1), RangeError)
assert.throws(() => api.narrow(4294967296), RangeError)
assert.throws(() => api.badge('staged', NaN), TypeError)
assert.equal(inputs, 0)
const before = releases
corrupt = true
assert.throws(() => api.load('bad', 'bytes'), TypeError)
corrupt = false
assert.equal(releases, before + 1)
assert.equal(inputs, 0)

const encode = TextEncoder.prototype.encode
const log = console.error
try {
  TextEncoder.prototype.encode = function(s) {
    if (s === 'second') {
      assert.equal(inputs, 1)
      assert.throws(() => api.class(1), /re-enter/)
    }
    return encode.call(this, s)
  }
  assert.equal(api.load('first', 'second'), 'firstsecond')
} finally {
  TextEncoder.prototype.encode = encode
}
assert.equal(inputs, 0)
assert.equal(api.class(7), 7)

const out = console.log
const stdout = [], stderr = []
try {
  console.log = line => stdout.push(line)
  console.error = line => stderr.push(line)
  api.lines('🎈')
  assert.deepEqual(stdout, ['🎈', 'one', 'two', 'no newline'])
  assert.deepEqual(stderr, ['on stderr'])
  api.print('ready')
  assert.deepEqual(stderr, ['on stderr', 'ready'])
  assert.equal(inputs, 0)

  const nested = await load(wasm)
  console.error = () => nested.class(42)
  let callbackError
  assert.throws(() => nested.print('nested'), e => {
    callbackError = e
    return /re-enter/.test(e.message)
  })
  assert.throws(() => nested.class(7), e => e === callbackError)

  let panic
  assert.throws(() => api.crash('xx'), e => {
    panic = e
    return e.message === 'index 2 out of bounds for array of size 1'
  })
  assert.equal(stdout.at(-1), 'before panic')
  // Leave the staged input in the discarded instance. Calling its free
  // export after the trap could overwrite the original error.
  assert.equal(inputs, 1)
  const count = calls
  assert.throws(() => api.class(42), e => e === panic)
  assert.throws(() => api.name(), e => e === panic)
  assert.equal(calls, count)
} finally {
  console.log = out
  console.error = log
}

const overflow = await load(wasm)
let stackError
assert.throws(() => overflow.overflow(-1), e => {
  stackError = e
  return e instanceof RangeError || e instanceof WebAssembly.RuntimeError
})
assert.throws(() => overflow.class(1), e => e === stackError)
