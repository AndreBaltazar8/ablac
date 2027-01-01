// The table of abla/crypto/x25519's public keys (X25519_BASE_TABLE): multiples of Ed25519's base point B (RFC 8032 section 5.1), which RFC 7748 section 4.1's map
// takes to X25519's base point 9. Two halves of sixteen entries: entry i of half h is P = the sum over the bits j of i of 2^(64 j + 32 h) B, as the three field
// elements y - x, y + x and 2 d x y of its affine coordinates, each five little-endian 64-bit limbs of 51 bits, 120 bytes an entry. Everything here is
// public, and computed with plain integers from the definitions.
//   node tools/x25519/base-table.mjs           prints the constant
//   node tools/x25519/base-table.mjs --check   compares it with the source's
import fs from 'node:fs'

const P = (1n << 255n) - 19n
const mod = n => ((n % P) + P) % P
const power = (b, e) => { let r = 1n; for (b = mod(b); e > 0n; e >>= 1n, b = b * b % P) if (e & 1n) r = r * b % P; return r }
const inverse = n => power(n, P - 2n)
const D = mod(-121665n * inverse(121666n))
// The unified affine addition of -x^2 + y^2 = 1 + d x^2 y^2.
const add = ([x1, y1], [x2, y2]) => {
  const k = D * x1 % P * x2 % P * y1 % P * y2 % P
  return [mod((x1 * y2 + x2 * y1) * inverse(1n + k)), mod((y1 * y2 + x1 * x2) * inverse(1n - k))]
}
// B: y = 4/5, and the even one of the two x with x^2 = (y^2 - 1) / (d y^2 + 1).
const y = mod(4n * inverse(5n))
const square = mod((y * y - 1n) * inverse(D * y * y + 1n))
let x = power(square, (P + 3n) / 8n)
if (mod(x * x - square) !== 0n) x = mod(x * power(2n, (P - 1n) / 4n))
if (x & 1n) x = P - x
if (mod(x * x - square) !== 0n) throw new Error('no square root for the base point')
if (mod((1n + y) * inverse(1n - y)) !== 9n) throw new Error("the base point's image is not 9")

const powers = [[x, y]]   // 2^(32 k) B
for (let k = 1; k < 8; k++) {
  let point = powers[k - 1]
  for (let i = 0; i < 32; i++) point = add(point, point)
  powers.push(point)
}
const limbs = n => {
  let hex = ''
  for (let i = 0n; i < 5n; i++) {
    let limb = (n >> (51n * i)) & ((1n << 51n) - 1n)
    for (let b = 0; b < 8; b++, limb >>= 8n) hex += Number(limb & 255n).toString(16).padStart(2, '0')
  }
  return hex
}
const rows = []
for (let half = 0; half < 2; half++) {
  for (let i = 0; i < 16; i++) {
    let point = [0n, 1n]
    for (let j = 0; j < 4; j++) if (i >> j & 1) point = add(point, powers[2 * j + half])
    const [px, py] = point
    for (const element of [mod(py - px), mod(py + px), mod(2n * D * px % P * py)]) rows.push(limbs(element))
  }
}
const text = 'private val X25519_BASE_TABLE =\n' + rows.map(row => '    "' + row.replace(/../g, '\\x$&') + '"').join(' +\n') + '\n'
if (process.argv[2] === '--check') {
  const source = fs.readFileSync(process.argv[3] ?? new URL('../../stdlib/abla/crypto/x25519/core.ab', import.meta.url), 'utf8')
  if (!source.includes(text)) { console.error('x25519: X25519_BASE_TABLE is not what tools/x25519/base-table.mjs makes'); process.exit(1) }
  console.log('x25519 base table ok (32 entries)')
} else process.stdout.write(text)
