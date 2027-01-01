#!/usr/bin/env bash
# Decision #91 A: the entry and output of a compile-time build call (compilerBuildProgram, buildProgram,
# wasmBuildModule) are read against the build file's directory, like imports: the same program, at the same place,
# whether the build runs from the repository root, from the file's own directory, or from a directory with a decoy of
# the entry (the file's own wins, no warning). An entry found only from the working directory fails
# (the v0.2.65 fallback is gone, #1044).
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
case "$compiler" in /*) ;; */*) compiler="$project_root/$compiler" ;; esac
cases=$project_root/tests/cases/build-paths/sub
out=$project_root/build/build-paths
fail() { echo "build-paths: $1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }
rm -rf "$out"; mkdir -p "$out/decoy"
built() { # $1 = directory to run from, $2 = build file, $3 = log
    rm -f "$out/child"
    (cd "$1" && "$compiler" build "$2" -o "$out/root" --fast --no-cache) > "$3" 2>&1 || fail "the build from $1 failed" "$3"
    [[ -x $out/child ]] || fail "no build/build-paths/child from $1" "$3"
    set +e; "$out/child"; local status=$?; set -e
    [[ $status == 7 ]] || fail "the child built from $1 exited $status, not 7 (wrong entry)"
}
built "$project_root" tests/cases/build-paths/sub/build.ab "$out/root.log"
built "$cases" build.ab "$out/own.log"
echo 'fun main: int = 9' > "$out/decoy/child.ab"
built "$out/decoy" "$cases/build.ab" "$out/decoy.log"
# The old working-directory reading is gone (#1044): from the root, an entry spelled from the root is not found beside
# the build file, and the build fails, whatever ABLA_BUILD_PATH_CWD says.
rm -f "$out/legacy-child"
if (cd "$project_root" && ABLA_BUILD_PATH_CWD=warn "$compiler" build tests/cases/build-paths/sub/legacy.ab -o "$out/legacy-root" \
    --fast --no-cache) > "$out/legacy.log" 2>&1; then fail "an entry spelled from the working directory built" "$out/legacy.log"; fi
[[ ! -e $out/legacy-child ]] || fail "the old reading wrote the output at the root's build/" "$out/legacy.log"
! grep -q 'BUILD_PATH_CWD' "$out/legacy.log" || fail "a working-directory diagnostic" "$out/legacy.log"
# Containment (the compile-time effect boundary): a build file's paths stay inside its project, the nearest abla.toml
# above it, else the repository root, else the working directory. ../../../../build above is inside; an escape above
# the repository is refused; an absolute path is allowed inside and refused outside; a dependency's build file, below
# its own abla.toml, cannot write into its consumer.
refused() { # $1 = build file, $2 = log
    if (cd "$project_root" && "$compiler" build "$1" -o "$out/refused" --fast --no-cache) > "$2" 2>&1; then
        fail "$1 built" "$2"
    fi
    grep -q 'error\[E_BUILD_PATH_OUTSIDE\]' "$2" || fail "$1 was refused without E_BUILD_PATH_OUTSIDE" "$2"
}
refused tests/cases/build-paths/sub/escape.ab "$out/escape.log"
[[ ! -e $project_root/../build-paths-escape ]] || fail "the escaping output was written"
# The refusal is placed at the path: the argument of the `#` site that spells it, also when the standard library's build call
# (wasmBuildModule) is the one refused; it had no place. A refused path is not also an invalid request (E_BUILD_PROGRAM_REQUEST).
placed() { # $1 = log, $2 = file:line:column of the path argument
    local near
    near=$(grep -A3 '^error\[E_BUILD_PATH_OUTSIDE\]' "$1" || true)
    grep -q -- "--> .*$2\$" <<<"$near" || fail "E_BUILD_PATH_OUTSIDE is not placed at $2" "$1"
    ! grep -q 'E_BUILD_PROGRAM_REQUEST' "$1" || fail "a refused path is also called an invalid request" "$1"
}
placed "$out/escape.log" "sub/escape.ab:7:5"
refused tests/cases/build-paths/sub/escape-wasm.ab "$out/escape-wasm.log"
placed "$out/escape-wasm.log" "sub/escape-wasm.ab:7:5"
call() { # $1 = entry, $2 = output: a build file's text
    printf 'import "abla/compiler"\nval built = #compilerBuildProgram("build-paths-generated", "%s", "%s", "host", "executable", true, false)\nfun main: int = if (built) 0 else 1\n' "$1" "$2"
}
call "$cases/child.ab" "$out/absolute-child" > "$out/absolute-inside.ab"
rm -f "$out/absolute-child"
(cd "$project_root" && "$compiler" build "$out/absolute-inside.ab" -o "$out/absolute-root" --fast --no-cache) > "$out/absolute-inside.log" 2>&1 ||
    fail "an absolute path inside the project was refused" "$out/absolute-inside.log"
[[ -x $out/absolute-child ]] || fail "no absolute-child" "$out/absolute-inside.log"
call "$cases/child.ab" "/nonexistent-build-paths-outside/child" > "$out/absolute-outside.ab"
refused "$out/absolute-outside.ab" "$out/absolute-outside.log"
mkdir -p "$out/consumer/.abla/packages/dependency"
printf 'name = "consumer"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$out/consumer/abla.toml"
printf 'name = "dependency"\nversion = "0.1.0"\nentry = "build.ab"\n' > "$out/consumer/.abla/packages/dependency/abla.toml"
cp "$cases/child.ab" "$out/consumer/.abla/packages/dependency/child.ab"
call child.ab ../../../consumer-owned > "$out/consumer/.abla/packages/dependency/build.ab"
refused "$out/consumer/.abla/packages/dependency/build.ab" "$out/dependency.log"
[[ ! -e $out/consumer/consumer-owned ]] || fail "the dependency wrote into its consumer"
# A manifest that only grants capabilities (no `name`) bounds nothing: inside a named project, a build file below such a
# manifest may write elsewhere in the project.
mkdir -p "$out/named/caps"
printf 'name = "named"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$out/named/abla.toml"
printf 'compileCapabilities = ["filesystem.write"]\n' > "$out/named/caps/abla.toml"
cp "$cases/child.ab" "$out/named/caps/child.ab"
call child.ab ../made > "$out/named/caps/build.ab"
rm -f "$out/named/made"
(cd "$project_root" && "$compiler" build "$out/named/caps/build.ab" -o "$out/named-root" --fast --no-cache) > "$out/named.log" 2>&1 ||
    fail "a capabilities-only manifest narrowed the boundary" "$out/named.log"
[[ -x $out/named/made ]] || fail "no named/made" "$out/named.log"
echo "build paths: read against the build file from the root, its directory and a decoy's; an entry spelled from the working directory fails; paths stay inside the build file's project (an escape, an absolute path outside, a dependency into its consumer: refused)"

# A regex literal needs the compile-time globals store, even with no build outputs.
# A file in place of build/ blocks it as reliably as a read-only cwd, including as root.
mkdir "$out/blocked" "$out/temp"
cd "$out/blocked"
export TMPDIR="$out/temp" ABLA_JIT_CACHE=0
echo 'fun main {}' >hello.ab
"$compiler" --emit-llvm hello.ab >/dev/null
[[ ! -e build ]] || fail "emit left build/ behind"
echo 'fun main = missing()' >bad.ab
if "$compiler" build bad.ab -o demo --no-cache >bad.log 2>&1; then fail "accepted bad program"; fi
[[ ! -e build ]] || fail "failed compile left build/ behind"
mkdir build
"$compiler" --emit-llvm hello.ab >/dev/null
[[ -d build ]] || fail "removed an existing build/"
cat >main.ab <<'PROGRAM'
import "abla/io"
import "abla/regex"

val pattern = #$regex("a+")
fun main { println("ready") }
PROGRAM
for mode in fast optimized; do
    set -- --no-cache --sidecar
    if [[ $mode == fast ]]; then set -- "$@" --fast; fi
    for debug in --debug --no-debug; do
        "$compiler" build "$@" "$debug" main.ab -o demo
        for file in demo demo.o demo.abi.json; do cp "$file" "$file.ref"; done
        mv build normal
        echo keep >build
        "$compiler" build "$@" "$debug" main.ab -o demo
        for file in demo demo.o demo.abi.json; do cmp "$file.ref" "$file"; done
        [[ $(cat build) == keep ]] || fail "overwrote the blocking file"
        rm build
        mv normal build
    done
done
"$compiler" --emit-llvm main.ab >normal.ll
mv build normal
echo keep >build
"$compiler" --emit-llvm main.ab >fallback.ll
cmp normal.ll fallback.ll
[[ $("$compiler" run main.ab) == ready ]]
[[ $("$compiler" run --fast main.ab) == ready ]]
if "$compiler" build bad.ab -o demo >bad.log 2>&1; then fail "accepted bad program"; fi
grep -F missing bad.log >/dev/null || fail "lost source diagnostic" bad.log
[[ -z $(ls -A "$TMPDIR") ]] || fail "compiler left scratch under TMPDIR"
# Stop the compiler while it writes IR to a full pipe. The cleanup process
# must survive a terminal interrupt sent to the whole foreground group.
if [[ $(uname -s) == Linux ]]; then
    raw=$compiler
    export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
    if [[ -x $compiler.bin ]]; then raw=$compiler.bin; fi
    # WNOHANG keeps the regression bounded. A live helper gives 0, no children gives -ECHILD.
    cat >wait.ab <<'PROGRAM'
import "abla/io"
import "abla/sys/linux"

trusted fun waitAny(): int = linuxSyscall4(61, -1, 0, 1, 0)
fun main { println("${waitAny()}") }
PROGRAM
    [[ $("$raw" run wait.ab) == -10 ]] || fail "run exposed a scratch child"
    [[ $("$raw" run --fast wait.ab) == -10 ]] || fail "fast run exposed a scratch child"
    # As a container's PID 1 the compiler would adopt even a detached waiter.
    if unshare -Urpf true 2>/dev/null; then
        [[ $(unshare -Urpf "$raw" run --fast wait.ab) == -10 ]] || fail "PID 1 adopted a scratch child"
    else
        echo "build paths: PID 1 check skipped (unprivileged PID namespace unavailable)"
    fi
    [[ -z $(ls -A "$TMPDIR") ]] || fail "run left scratch under TMPDIR"
    node - "$raw" <<'NODE'
const {spawn} = require("node:child_process")
const {readdirSync, statSync} = require("node:fs")
const assert = require("node:assert/strict")
const child = spawn(process.argv[2], ["--emit-llvm", "main.ab"],
                    {detached: true, stdio: ["ignore", "pipe", "inherit"]})
const tmp = process.env.TMPDIR
const limit = setTimeout(() => {
    process.kill(-child.pid, "SIGKILL")
    throw Error("waiting for compiler output")
}, 60000)
child.stdout.once("readable", () => {
    const dirs = readdirSync(tmp)
    assert.equal(dirs.length, 1)
    assert.equal(statSync(tmp + "/" + dirs[0]).mode & 0o777, 0o700)
    process.kill(-child.pid, "SIGINT")
})
child.on("exit", (code, signal) => {
    clearTimeout(limit)
    assert.equal(signal, "SIGINT")
    const deadline = Date.now() + 5000
    const poll = setInterval(() => {
        if (readdirSync(tmp).length === 0) clearInterval(poll)
        else assert(Date.now() < deadline, "scratch left after SIGINT")
    }, 20)
})
NODE
fi

# Block temp too. Builds can still stage beside -o. No directory works for
# run, emit, or an output with a regular file as its parent.
export TMPDIR="$PWD/build"
"$compiler" build main.ab -o sub/demo --no-cache
[[ $(sub/demo) == ready ]]
[[ -z $(find sub -name '.abla-scratch-*' -print) ]] || fail "scratch beside output"
blocked() {
    local status=0
    "$compiler" "$@" >log 2>&1 || status=$?
    local expected=1
    if [[ $1 == --emit-llvm ]]; then expected=153; fi
    [[ $status == "$expected" ]] || fail "$* exited $status" log
    [[ $(wc -l <log) == 1 ]] && grep -F 'error[E_BUILD_IO]' log | grep -F 'not a directory' >/dev/null ||
        fail "$* missing staging path and reason" log
}
blocked build main.ab
grep -F 'build/abla-out' log >/dev/null || fail "missing default output path" log
if command -v lld-link >/dev/null; then
    blocked build main.ab --target x86_64-windows
    grep -F "'build/abla-out.exe'" log >/dev/null || fail "missing default Windows output path" log
fi
blocked build main.ab -o demo/app
blocked build --fast main.ab -o demo/app
blocked run main.ab
blocked --emit-llvm main.ab
[[ $(cat build) == keep ]] || fail "overwrote the blocking file"
