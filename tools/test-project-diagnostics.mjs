// Real project selection, with no downloads or dependency checkout.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const compiler = resolve(process.argv[2] ?? 'build/ablac')
const cwd = mkdtempSync(resolve(tmpdir(), 'abla-project-diagnostics-'))
const write = (name, text) => writeFileSync(resolve(cwd, name), text)
const run = (args, status = 0, input) => {
  const result = spawnSync(compiler, args.split(' '), {
    cwd, input, encoding: 'utf8', maxBuffer: 128 << 20,
    env: { ...process.env, ABLA_PACKAGE_CACHE: resolve(cwd, 'packages'), ABLA_CACHE_DIR: resolve(cwd, 'cache') }
  })
  assert.equal(result.status, status, args + '\n' + result.stderr)
  return input ? result.stdout : result.stderr
}
const project = 'check --offline --project .'
const legacy = '--diagnostic-format=legacy '
const main = 'fun main: int = 0\n'
const manifest = 'name = "hello"\nentry = "main.ab"\n'
const spelling = 'W_MANIFEST_SPELLING'
try {
  write('main.ab', main)
  const typo = '# café\r\n  visiblity = "imports"\r\n' + manifest
  write('abla.toml', typo)
  for (const command of [project, 'check --offline main.ab', 'test --offline main.ab', 'package install --offline']) {
    const err = run(command)
    assert.equal(err.split(spelling).length, 2, command + err)
    assert.match(err, /visiblity. isn't a setting Abla knows\. Did you mean .visibility.\?/)
    assert.match(err, /abla\.toml:2:3/)
  }
  for (const command of [legacy + project, 'fmt main.ab', '--version']) assert.ok(!run(command).includes(spelling))

  const calls = [
    ['initialize', { workspaceRoots: [cwd], clientName: 'manifest', clientVersion: '1', analysisMode: 'graph-v2' }],
    ['analyze', { roots: [resolve(cwd, 'main.ab')], fields: ['diagnostics'] }]
  ]
  const input = calls.map(([method, params], id) => JSON.stringify({ schema: 1, id: id + 1, method, params })).join('\n') + '\n'
  const snapshot = JSON.parse(run('analyze --stdio', 0, input).trim().split('\n')[1]).result
  assert.ok(snapshot.complete)
  assert.equal(snapshot.issues.length, 1)
  const [issue] = snapshot.issues
  assert.equal(issue.code, spelling)
  assert.equal(issue.severity, 'warning')
  assert.equal(issue.uri, pathToFileURL(resolve(cwd, 'abla.toml')).href)
  assert.equal(Buffer.from(typo).subarray(issue.range.start, issue.range.end).toString(), 'visiblity')

  write('abla.toml', typo + 'visibility = "imports"\nmetadata = "abc"\n[custom]\nversin = "2"\n')
  assert.equal(run(project), '')
  write('abla.toml', manifest + '[dependecies]\n')
  assert.match(run(project), /Did you mean .\[dependencies\]/)
  write('abla.toml', manifest + '[dependecies]\ntool = { git = "example", tag = "v1" }\n')
  assert.match(run(project, 1), /Did you mean .\[dependencies\]/)
  write('abla.toml', manifest + '[dependecies]\n[dependencies]\n')
  assert.equal(run(project), '')
  write('abla.toml', manifest + '[project]\nvisibily = "imports"\n[exports]\n"versin" = "main.ab"\n')
  const near = run(project)
  assert.equal(near.split(spelling).length, 2)
  assert.match(near, /visibily.*visibility/)
  write('abla.toml', manifest.replace('entry', 'entyr'))
  assert.match(run(project, 1), /Did you mean .entry./)
  write('abla.toml', 'entry = true\n')
  assert.match(run(project, 1), /abla.toml:1:1\nhelp: Quote the path/)
  assert.match(run(legacy + project, 1), /the compiler reads only/)

  write('abla.toml', manifest)
  mkdirSync(resolve(cwd, 'lib'))
  write('lib/abla.toml', typo)
  write('lib/helper.ab', 'fun value: int = 1\n')
  write('main.ab', 'import "lib/helper.ab"\nfun main: int = value()\n')
  assert.ok(!run(project).includes(spelling))
  for (const [source, hint] of [['abla/IO', 'abla/io'], ['abla/io.ab', 'abla/io'], ['package/fancy', '[dependencies]'], ['Helper.ab', 'helper.ab']]) {
    write('helper.ab', 'fun value: int = 1\n')
    write('main.ab', 'import "' + source + '"\n' + main)
    const err = run(project, 1)
    assert.match(err, /main.ab:1:1/)
    assert.ok(err.split('help: ')[1].includes(hint), err)
  }
  write('main.ab', main)
  for (const cmd of ['fmt gone.ab', 'fix gone.ab', 'new dir/name']) assert.match(run(cmd, 2), /help:/)

  const url = 'https://127.0.0.1:9/tool.git'
  write('abla.toml', manifest + '[dependencies]\ntool = { git = "' + url + '", tag = "v2" }\n')
  write('abla.lock', [
    'version = 2', '[[package]]', 'name = "tool"', 'provider = "git"', 'identity = "git:' + url + '"',
    'source = "' + url + '"', 'selector-kind = "tag"', 'selector = "v1"', 'revision = "' + 'a'.repeat(40) + '"',
    'digest = "' + 'b'.repeat(40) + '"', 'entry = "src/main.ab"', ''
  ].join('\n'))
  const disagreement = run(project, 1)
  assert.match(disagreement, /E_PACKAGE_LOCK_DISAGREEMENT.*v2.*v1/)
  assert.match(disagreement, /abla.toml:4:1/)
  assert.match(run(legacy + project, 1), /E_PACKAGE_OFFLINE_MISS/)
  console.log('project, import and command diagnostics passed')
} finally {
  rmSync(cwd, { recursive: true, force: true })
}
