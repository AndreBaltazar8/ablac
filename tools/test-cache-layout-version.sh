#!/usr/bin/env bash
# Boxed float identity and compile-time lifting changed: every cache that keeps
# compiled code names the layout's version, so no entry an older compiler left
# (keyed by the older version) is reused, even by a compiler whose image hash
# matched. The native build's entries name v19 (and its partitions v5); the
# `ablac run` record names abla-run-object-v12, and a record with the older
# header is a miss.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case $compiler in /*) ;; *) compiler=$project_root/$compiler ;; esac
work="$project_root/build/cache-layout-version"
rm -rf "$work"
mkdir -p "$work/copy" "$work/cache"
cp -R "$project_root/tests/cases/cache-dir/." "$work/copy/"
fail() {
    echo "cache layout version: $1" >&2
    exit 1
}
unset ABLA_CACHE_DIR

(cd "$work/copy" && "$compiler" build main.ab -o out/main --fast --cache-dir "$work/cache" \
    > build.log 2>&1) || { cat "$work/copy/build.log" >&2; fail "the build failed"; }
entries=$(ls "$work/cache")
grep -q -- '-llvm21-v19-' <<<"$entries" || fail "no native entry names v19: $entries"
if grep -q -- '-llvm21-v18-' <<<"$entries"; then fail "a native entry names v18"; fi

run() { # the run's cache decision, as ABLA_JIT_CACHE_TRACE reports it
    (cd "$work/copy" && ABLA_JIT_CACHE_TRACE=1 "$compiler" run --cache-dir "$work/cache" main.ab \
        2>&1 >/dev/null | grep '^\[jit-cache\] \(hit\|miss\|off\)' | head -1 | cut -d' ' -f2) || true
}
run > /dev/null
[[ $(run) == hit ]] || fail "a second run missed its own record"
record=$(ls "$work/cache"/run-*.record 2>/dev/null | head -1)
[[ -n $record ]] || fail "the run left no record"
[[ $(head -1 "$record") == abla-run-object-v12 ]] || fail "the record's header is $(head -1 "$record")"
# The record an older compiler would have written: the same, under the older header.
{ echo abla-run-object-v11; tail -n +2 "$record"; } > "$record.older"
mv "$record.older" "$record"
[[ $(run) == miss ]] || fail "a record with the older header was reused"

# A writer may die after the temporary is synced but before the rename.
# On Linux with strace, inject SIGKILL at that exact rename. The remaining
# temporary cannot satisfy another build.
(
    cd "$work/copy"
    cache="$work/cache"
    marker=$(find "$cache" -name 'native-*-llvm21-v19-*.source' -print -quit)
    [[ -s $marker ]] || fail 'missing native metadata'
    node --input-type=module - "$compiler" "$cache" "$marker" <<'JS'
// The native metadata commit marker is a checksum line followed by eight
// byte-counted fields. Break each field, even when its contents aren't used
// in this program. Check a real miss, the repaired bytes and a warm hit.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {readFileSync, writeFileSync} from 'node:fs'

const [compiler, cache, path] = process.argv.slice(2)
const original = readFileSync(path)
function build(miss) {
    const p = spawnSync(compiler, ['build','main.ab','--fast','-o','out/main','--cache-dir',cache],
        {encoding:'utf8', env:{...process.env, ABLA_COMPILER_MEMORY_TRACE:'1'}})
    assert.equal(p.status, 0, p.stderr)
    assert.equal(p.stderr.includes('frontend.parse.begin'), miss, p.stderr)
    assert.deepEqual(readFileSync(path), original)
}
function damaged(bytes) {
    writeFileSync(path, bytes)
    build(true)
}
build(false)
let cursor = original.indexOf(10) + 1
let legacyEnd
damaged(original.subarray(0,0))
for (let i=0; i<8; i++) {
    if (i===7) legacyEnd=cursor
    damaged(original.subarray(0,cursor))
    const start = original.indexOf(10,cursor) + 1
    const length = Number(original.toString('ascii',cursor,start-1))
    const flipped = Buffer.from(original)
    // An empty field's only byte besides its separator is its length.
    flipped[length ? start : cursor] ^= 1
    damaged(flipped)
    cursor = start + length
}
assert.equal(cursor, original.length)
damaged(Buffer.concat([original,Buffer.from('x')]))
// Recompute the digest so these exercise the framing checks themselves.
function checked(data) {
    function hash(seed, factor, modulus) {
        let i=0, h=seed
        for (; i+4<=data.length; i+=4) h=(h*factor+data.readUInt32LE(i)+1)%modulus
        for (; i<data.length; i++) h=(h*factor+data[i]+1)%modulus
        return h
    }
    const header = [data.length,hash(17,257,1000000007),hash(31,263,1000000009)].join('-')
    return Buffer.concat([Buffer.from(header+'\n'),data])
}
const payload=original.subarray(original.indexOf(10)+1)
assert.deepEqual(checked(payload),original)
// A well-formed seven-field record from the old layout must miss too.
damaged(checked(original.subarray(original.indexOf(10)+1,legacyEnd)))
damaged(checked(Buffer.concat([payload,Buffer.from('x')])))
// A wrapping parser would read the original length and accept the entry.
const firstEnd = payload.indexOf(10)
const overflow = (1n << 64n) + BigInt(payload.subarray(0, firstEnd).toString())
damaged(checked(Buffer.concat([Buffer.from(String(overflow)),payload.subarray(firstEnd)])))
build(false)
JS
    cp "$marker" expected
    build() { "$compiler" build main.ab --fast -o "$1" --cache-dir "$cache"; }
    if [[ $(uname) = Linux ]] && command -v strace >/dev/null && strace -o probe -e inject=rename:error=EIO true 2>/dev/null; then
        rm "$marker"
        trace=(strace -s 1024 -e trace=rename -o renames)
        # Trace the compiler itself, not the development launcher's supervisors. The launcher
        # is what names the toolchain's directory, so do it here.
        payload=("$compiler")
        if [[ -x $compiler.bin ]]; then payload=(env ABLA_SYSROOT="${ABLA_SYSROOT:-$project_root}" "$compiler.bin"); fi
        args=("${payload[@]}" build main.ab --fast -o out/main --cache-dir "$cache")
        "${trace[@]}" "${args[@]}"
        count=$(awk -v path="$marker" '/^rename\(/ {n++; if (index($0, ", \"" path "\"")) print n}' renames)
        [[ $count =~ ^[0-9]+$ ]] || fail 'missing commit rename'
        rm "$marker"
        status=0
        { "${trace[@]}" -e "inject=rename:error=EIO:signal=SIGKILL:when=$count" "${args[@]}" || status=$?; } 2>killed.log
        [[ $status == 137 && ! -e $marker ]] || fail "killed publish returned $status"
        cmp expected "$marker".tmp.*
        build out/main
        cmp expected "$marker"
    else
        echo 'cache layout version: kill at rename skipped (needs Linux strace injection)'
    fi

    rm "$marker"
    build out/first & first=$!
    build out/second & second=$!
    wait "$first"
    wait "$second"
    cmp expected "$marker"
    cmp out/first out/main
    cmp out/second out/main

    cat >main.ab <<'AB'
import "lib/answer.ab"
fun main: int = amount(Entry(10)) + bonus + #extra()
AB
    cat >baseline <<'AB'
class Entry(val n: int, val tax: int = 1)
fun amount(item: Entry, rate: int = 1): int = item.n * rate + item.tax
val bonus = 2
compile fun extra(): int = 3
AB
    check_edit() {
        sed "$1" baseline >lib/answer.ab
        build out/main
        code=0
        out/main || code=$?
        [[ $code == "$2" ]] || fail "$1 produced $code instead of $2"
    }
    check_edit '' 16
    check_edit 's/val tax: int = 1/val padding: int = 5, val tax: int = 6/' 21
    check_edit 's/rate: int = 1/rate: int = 1, fee: int = 10/;s/+ item.tax/+ item.tax + fee/' 26
    check_edit 's/bonus = 2/bonus = 4/' 18
    check_edit 's/int = 3$/int = 6/' 19
    check_edit '' 16
)
echo "cache layout version: native v19 and run v12, corruption, concurrent writes and changed imports passed"
