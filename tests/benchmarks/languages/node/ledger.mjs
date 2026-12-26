import fs from 'node:fs'
import { StringDecoder } from 'node:string_decoder'

const [input, accounts, prefix] = process.argv.slice(2)
const names = new Map()
const totals = new Map()
for (const { account, team } of JSON.parse(fs.readFileSync(accounts, 'utf8'))) {
  if (!account || !team || names.has(account)) throw Error('invalid account')
  names.set(account, team)
}

let header, day, id, amount
function column(name) {
  const at = header.indexOf(name)
  if (at < 0 || header.lastIndexOf(name) !== at) throw Error('invalid column ' + name)
  return at
}

function record(row) {
  if (!header) {
    header = row
    day = column('date')
    id = column('account')
    amount = column('amount')
    return
  }
  if (row.length !== header.length) throw Error('wrong row width')
  const team = names.get(row[id])
  if (!team) throw Error('unknown account')
  const date = row[day]
  if (!/^\d{4}-\d\d-\d\d$/.test(date) || new Date(date).toISOString().slice(0, 10) !== date)
    throw Error('invalid date')
  const price = row[amount]
  if (!/^-?\d+\.\d\d$/.test(price)) throw Error('invalid amount')
  const cents = BigInt(price.replace('.', ''))
  const key = date.slice(0, 7) + team
  const total = (totals.get(key) ?? 0n) + cents
  if (BigInt.asIntN(64, cents) !== cents || BigInt.asIntN(64, total) !== total)
    throw Error('overflow')
  totals.set(key, total)
}

// CSV for the generated inputs. Keep state across chunks, including a
// possible second quote or LF just beyond the end of the buffer.
let row = [], field = '', quoted = false, closed = false, cr = false
function chunk(text) {
  let start = 0
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i)
    if (cr) {
      if (c !== 10) throw Error('expected LF')
      cr = false
      start = i + 1
    } else if (quoted) {
      if (c !== 34) continue
      field += text.slice(start, i)
      quoted = false
      closed = true
      start = i + 1
    } else if (c === 34) {
      if (closed) field += '"'
      else if (i !== start || field) throw Error('unexpected quote')
      quoted = true
      closed = false
      start = i + 1
    } else if (c === 44 || c === 10 || c === 13) {
      row.push(field + text.slice(start, i))
      field = ''
      closed = false
      start = i + 1
      if (c !== 44) {
        record(row)
        row = []
        cr = c === 13
      }
    } else if (closed) throw Error('unexpected character after quote')
  }
  field += text.slice(start)
}

const fd = fs.openSync(input, 'r')
const buffer = Buffer.alloc(65536)
const decoder = new StringDecoder('utf8')
for (;;) {
  const n = fs.readSync(fd, buffer, 0, buffer.length, null)
  if (!n) break
  chunk(decoder.write(buffer.subarray(0, n)))
}
fs.closeSync(fd)
chunk(decoder.end())
if (quoted || cr) throw Error('incomplete record')
if (row.length || field || closed) record([...row, field])

function save(path, text) {
  const tmp = path + '.tmp'
  const out = fs.openSync(tmp, 'wx')
  fs.writeFileSync(out, text)
  fs.fsyncSync(out)
  fs.closeSync(out)
  fs.renameSync(tmp, path)
}

const csv = ['month,team,cents']
const json = []
for (const key of [...totals.keys()].sort()) {
  const month = key.slice(0, 7), team = key.slice(7), cents = totals.get(key)
  const escaped = /[",\r\n]/.test(team) ? '"' + team.replaceAll('"', '""') + '"' : team
  csv.push([month, escaped, cents].join(','))
  json.push('{"month":' + JSON.stringify(month) + ',"team":' + JSON.stringify(team) + ',"cents":' + cents + '}')
}
save(prefix + '.json', '[' + json.join(',') + ']\n')
save(prefix + '.csv', csv.join('\n') + '\n')
