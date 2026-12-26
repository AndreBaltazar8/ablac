// The oracle works from integer cents and the known teams before CSV encoding.
// Its largest possible sum is below 20 billion, exact in a JS Number.
import { closeSync, openSync, statSync, writeFileSync } from 'node:fs'

const accounts = [
  { account: 'A', team: 'R&D, West' },
  { account: 'B', team: 'Sales' },
  { account: 'C', team: 'R&D, West' },
]

export const workloads = {
  plain: null,
  long: '"hello,\r\n' + 'a'.repeat(4090) + '""' + 'z'.repeat(4096) + '"',
  prose: '"' + ('a'.repeat(63) + '\n').repeat(128) + '"',
  dense: '"hello,\r\n' + 'aaaaaa""'.repeat(1024) + '"',
}

export function generate(name, smoke) {
  const plain = name === 'plain'
  const count = smoke ? 120 : plain ? 2_000_000 : 8192
  writeFileSync('accounts.json', JSON.stringify(accounts))
  const fd = openSync('ledger.csv', 'w')
  let block = 'date,account,amount,memo\n'
  const totals = new Map()
  for (let i = 0; i < count; i++) {
    const month = '2024-' + String(i % 12 + 1).padStart(2, '0')
    const { account, team } = accounts[Math.floor(i / 12) % accounts.length]
    const cents = (i % 7 === 0 ? -1 : 1) * (i % 9999)
    const key = month + team
    totals.set(key, (totals.get(key) ?? 0) + cents)
    const price = (cents < 0 ? '-' : '') + Math.floor(Math.abs(cents) / 100) +
      '.' + String(Math.abs(cents) % 100).padStart(2, '0')
    const head = month + '-01,' + account + ',' + price + ','
    // 50 bytes per record. Compensate for the 25-byte header on the last row.
    block += (plain ? head.padEnd(i === count - 1 ? 24 : 49, 'x') : head + workloads[name]) + '\n'
    if (block.length >= 1_000_000 || i + 1 === count) {
      writeFileSync(fd, block)
      block = ''
    }
  }
  closeSync(fd)
  const bytes = statSync('ledger.csv').size
  if (plain && bytes !== count * 50) throw Error('unexpected input size')
  const rows = [...totals.keys()].sort().map(key => ({
    month: key.slice(0, 7), team: key.slice(7), cents: totals.get(key),
  }))
  const csv = rows.map(r => [r.month, r.team === 'Sales' ? 'Sales' : '"R&D, West"', r.cents].join(','))
  return {
    bytes, count,
    json: JSON.stringify(rows) + '\n',
    csv: 'month,team,cents\n' + csv.join('\n') + '\n',
  }
}
