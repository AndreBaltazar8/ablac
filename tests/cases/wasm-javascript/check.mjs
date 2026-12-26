import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const path = process.argv[2]
const abi = JSON.parse(readFileSync(path + '.abi.json'))
const result = abi.exports.find(item => item.symbol === 'badge').result
assert.equal(result.abi, 'owned-bytes-handle')
assert.equal(result.validUntilRelease, true)
assert.equal(result.releaseExactlyOnce, true)
let stderr = '', panic
const text = (p, n) => Buffer.from(api.memory.buffer, p, n).toString('utf8')
const { instance } = await WebAssembly.instantiate(readFileSync(path), {
  abla_host: {
    panic(p, n) { assert.equal(panic, undefined); panic = text(p, n) },
    write(fd, p, n) { assert.equal(fd, 2); stderr += text(p, n); return n }
  }
})
const api = instance.exports
const data = api[result.data], length = api[result.length], release = api[result.release]
const read = h => text(data(h), Number(length(h)))
const name = api.name()
const badge = api.badge(data(name), length(name), 41n)
assert.notEqual(name, badge)
release(name)
const big = api.grow()
assert.equal(read(big), 'abc'.repeat(600000))
assert.equal(read(badge), 'Zoë\0🎈: 41')
release(big)
release(badge)
const empty = api.empty()
assert.notEqual(empty, 0)
assert.equal(length(empty), 0n)
release(empty)
const pages = api.memory.buffer.byteLength
for (let i = 0; i < 10000; ++i) release(api.name())
assert.equal(api.memory.buffer.byteLength, pages)
assert.throws(() => api.fail(2n), WebAssembly.RuntimeError)
assert.equal(panic, 'index 2 out of bounds for array of size 2')
assert.equal(stderr, 'panic: unrelated output\n')
