// Standalone three-way comparison. Run under taskset to pin all children.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { cpus, release } from 'node:os'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { generate, workloads } from '../../tests/benchmarks/languages/ledger.mjs'

const [compiler, directory, option] = process.argv.slice(2)
if (!compiler || !directory || ![undefined, '--smoke'].includes(option) || process.argv.length > 5) {
  console.error('usage: node tools/bench-languages/ledger.mjs COMPILER NEW_DIRECTORY [--smoke]')
  process.exit(2)
}
const root = fileURLToPath(new URL('../..', import.meta.url))
const sources = resolve(root, 'tests/benchmarks/languages')
const output = resolve(directory)
const smoke = option === '--smoke'
const rounds = smoke ? 1 : 9
const ablac = compiler.includes('/') ? resolve(compiler) : compiler
mkdirSync(output)
process.env.ABLA_SYSROOT = root
process.env.ABLA_STDLIB = resolve(root, 'stdlib')
const run = (file, ...args) => execFileSync(file, args, { cwd: root, encoding: 'utf8' }).trim()
const inputs = ['tools/bench-languages/ledger.mjs', 'tools/bench-languages/measure.ab',
  ...['ledger.mjs', 'abla/ledger.ab', 'go/ledger.go', 'node/ledger.mjs']
    .map(name => 'tests/benchmarks/languages/' + name)]
const info = {
  commit: run('git', 'rev-parse', 'HEAD'),
  abla: run(ablac, '--version'), go: run('go', 'version'), node: process.version,
  cpu: cpus()[0].model, kernel: release(), rounds, smoke,
}
console.log(info)
info.sha256 = Object.fromEntries(inputs.map(name =>
  [name, createHash('sha256').update(readFileSync(resolve(root, name))).digest('hex')]))
run(ablac, 'build', 'tools/bench-languages/measure.ab', '-o', resolve(output, 'measure'))
run(ablac, 'build', resolve(sources, 'abla/ledger.ab'), '-o', resolve(output, 'abla-ledger'))
run('go', 'build', '-o', resolve(output, 'go-ledger'), resolve(sources, 'go/ledger.go'))
process.chdir(output)
const commands = [
  ['Abla', './abla-ledger'],
  ['Go', './go-ledger'],
  ['Node', process.execPath, resolve(sources, 'node/ledger.mjs')],
]
const results = {}
for (const name of Object.keys(workloads)) {
  const { count, bytes, csv, json } = generate(name, smoke)
  const samples = []
  results[name] = { count, bytes, samples }
  for (let round = -1; round < rounds; round++) {
    for (let pos = 0; pos < commands.length; pos++) {
      const [language, ...args] = commands[(round + 1 + pos) % commands.length]
      for (const ext of ['csv', 'json']) rmSync('report.' + ext, { force: true })
      const ns = Number(execFileSync('./measure', ['1', 'stdout', 'stderr', ...args,
        'ledger.csv', 'accounts.json', 'report'], { encoding: 'utf8' }))
      if (!Number.isSafeInteger(ns) || ns <= 0) throw Error('invalid clock result')
      for (const [ext, expected] of Object.entries({ csv, json })) {
        if (!readFileSync('report.' + ext).equals(Buffer.from(expected)))
          throw Error([name, language, round, ext, 'output mismatch'].join(' '))
      }
      if (round >= 0) samples.push({ round, language, ns })
    }
  }
  for (const [language] of commands) {
    const ms = samples.filter(s => s.language === language).map(s => s.ns / 1e6).sort((a, b) => a - b)
    console.log(name, bytes, language, 'median, min, max (ms)',
      ...[ms[rounds >> 1], ms[0], ms.at(-1)].map(n => n.toFixed(2)))
  }
}
writeFileSync('results.json', JSON.stringify({ info, results }, null, 2) + '\n')
