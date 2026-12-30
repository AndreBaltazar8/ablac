#!/usr/bin/env bash
# `ablac run` keeps the object the JIT generated: a rerun of an unchanged program
# adds it without compiling (same output and status), and editing any module of the
# program compiles afresh. (The program imports abla/json, whose subparser
# registrations are top-level compile actions: they do not prevent caching.)
set -euo pipefail
# (These checks read the default cache, build/.abla-cache under the working directory.)
unset ABLA_CACHE_DIR

if [[ $# -ne 1 ]]; then
    printf 'usage: %s <self-hosted-compiler>\n' "$0" >&2
    exit 2
fi
compiler=$(cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")
work=$(mktemp -d "${TMPDIR:-/tmp}/abla-jit-cache.XXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"

printf 'fun greeting(): string = "first"\n' >helper.ab
cat >main.ab <<'SOURCE'
import "abla/io"
import "abla/json"
import "abla/process/arguments"
import "./helper.ab"

fun word(): string = "seven"
val input = #word()
val document = $json {"answer": 42}

fun main: int {
    println("${greeting()} $input ${processArgument(0)}")
    32 + input.size + jsonStringify(document).size - 8
}
SOURCE

# Runs main.ab with argument $1; prints "<exit> <stdout>|<cache decisions>".
run() {
    local status=0
    ABLA_JIT_CACHE_TRACE=1 "$compiler" run main.ab -- "$1" >out.txt 2>err.txt || status=$?
    printf '%s %s|%s\n' "$status" "$(cat out.txt)" "$(grep -o '\[jit-cache\] [a-z]*' err.txt | tr '\n' ' ')"
}
expect() {
    if [[ $2 != "$1" ]]; then
        printf 'jit object cache: expected %q, got %q\n' "$1" "$2" >&2
        cat err.txt >&2
        exit 1
    fi
}

expect '42 first seven a|[jit-cache] miss [jit-cache] stored ' "$(run a)"
expect '42 first seven b|[jit-cache] hit ' "$(run b)"
cp build/.abla-cache/run-*.o first.o
printf 'fun greeting(): string = "second"\n' >helper.ab
expect '42 second seven c|[jit-cache] miss [jit-cache] stored ' "$(run c)"
expect '42 second seven d|[jit-cache] hit ' "$(run d)"
sed 's/"seven"/"eight"/' main.ab >main.next && mv main.next main.ab
expect '42 second eight e|[jit-cache] miss [jit-cache] stored ' "$(run e)"
expect '42 second eight f|[jit-cache] hit ' "$(run f)"
status=0
ABLA_JIT_CACHE=0 ABLA_JIT_CACHE_TRACE=1 "$compiler" run main.ab -- g >out.txt 2>err.txt || status=$?
expect '42 second eight g|[jit-cache] off ' "$status $(cat out.txt)|$(grep -o '\[jit-cache\] [a-z]*' err.txt | tr '\n' ' ')"
# One record per entry: the replaced records' objects are gone.
expect 1 "$(find build/.abla-cache -name 'run-*.o' | wc -l | tr -d ' ')"

# Removing main from the source invalidates the previously working entry.
mv main.ab original.ab
printf '@export("greeting_length")\nfun length(): int = 42\n' >main.ab
expect '1 |[jit-cache] miss ' "$(run h)"
grep -q '^error\[E_NO_MAIN\]' err.txt
mv original.ab main.ab
expect '42 second eight i|[jit-cache] hit ' "$(run i)"

# A previous build's complete object and a partial object both differ from
# the one recorded for the current program. Recompile before running either.
objects=(build/.abla-cache/run-*.o)
cp first.o "${objects[0]}"
expect '42 second eight j|[jit-cache] miss [jit-cache] stored ' "$(run j)"
printf 'incomplete object\n' >"${objects[0]}"
expect '42 second eight k|[jit-cache] miss [jit-cache] stored ' "$(run k)"
expect '42 second eight l|[jit-cache] hit ' "$(run l)"

# A lost block can leave the file length and the start and end intact. Test
# real journal and warning bytes, including text the runner would replay.
mkdir damaged
cd damaged
printf 'compileCapabilities = ["filesystem.read"]\n' >abla.toml
node --input-type=module - "$compiler" <<'JS'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {writeFileSync, readFileSync, readdirSync} from 'node:fs'

const names = Array.from({length: 56}, (_, i) => 'input' + i + '_'.repeat(160))
let program = 'import "abla/compiler"\nimport "abla/fs"\nimport "abla/io"\n'
for (const name of names) writeFileSync(name, "a")
program += '#compilerGrant("filesystem.read")\ncompile fun measure(): int {\n    var n = 0\n'
for (const name of names) program += '    n += path("' + name + '").readText().size\n'
program += '    n\n}\nval answer = #measure()\nfun main { println("$answer") }\n'
for (let i = 0; i < 64; ++i) program += "fun example" + i + " {\n    val b = [1, 2]\n    for (x in b) b.clear()\n}\n"
writeFileSync('main.ab', program)
function check(decision) {
  const {status, stdout, stderr} = spawnSync(process.argv[2], ['run', '--fast', 'main.ab'],
      {env: {...process.env, ABLA_JIT_CACHE_TRACE: '1'}, encoding: 'utf8'})
  assert.equal(status, 0, stderr.slice(0, 500))
  assert.equal(stdout, names.length + '\n')
  assert.ok(stderr.includes('[jit-cache] ' + decision + ' '), stderr.slice(0, 500))
  return stderr.replace(/^\[jit-cache\].*\n/gm, '')
}
const warnings = check('miss')
assert.ok(warnings.includes('W_LOOP_SHRINKS_ARRAY'))
assert.equal(check('hit'), warnings)
const root = 'build/.abla-cache/'
const records = readdirSync(root).filter(x => /^run-.*\.record$/.test(x))
assert.equal(records.length, 1)
const record = root + records[0]
const object = readFileSync(record, 'utf8').split('\n')[1]
function damage(path, edit) {
  writeFileSync(path, edit(readFileSync(path)))
  assert.equal(check('miss'), warnings)
  assert.equal(check('hit'), warnings)
}
for (const file of [object, record]) {
  damage(file, bytes => bytes.subarray(0, -1))
  damage(file, () => Buffer.alloc(0))
  damage(file, bytes => bytes.fill(0))
}
for (const field of ['warning[W_LOOP_SHRINKS_ARRAY]', 'abla-inputs-v1\n']) {
  damage(record, bytes => {
    const start = bytes.indexOf(field)
    assert.ok(start >= 0)
    const limit = field.startsWith('warning') ? bytes.indexOf('abla-inputs-v1\n') : bytes.length - 17
    const block = Math.ceil((start + field.length) / 4096) * 4096
    assert.ok(block + 4096 < limit)
    return bytes.fill(0, block, block + 4096)
  })
}
JS
printf '%s\n' 'JIT object cache: hit on rerun, miss on a changed module'
