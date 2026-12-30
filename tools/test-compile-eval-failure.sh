#!/usr/bin/env bash
# A native generation can fail before the interpreter discovers an intrinsic
# it cannot perform. Keep the primary cause, including the actual wait kind.
set -euo pipefail
compiler=${1:-build/ablac.bin}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/compile-eval-failure
mkdir -p "$out"
export LC_ALL=C
export ABLA_COMPILE_EVAL=jit ABLA_COMPILE_EVAL_TRACE=0 ABLA_CODEGEN_UNITS=2 ABLA_CODEGEN_UNITS_MINIMUM=1
export ABLA_CODEGEN_CACHE=0 ABLA_CACHE_DIR=$out/blocked
mkdir -p "$ABLA_CACHE_DIR"
touch "$ABLA_CACHE_DIR/ct-units"
echo 'compileCapabilities = ["trusted.native"]' >"$out/abla.toml"
cat >"$out/main.ab" <<'AB'
import "abla/compiler"
import "abla/runtime/scalar"
import "abla/unsafe/memory/raw"
#compilerGrant("trusted.native")
trusted fun readWord(): int = ablaRuntimeLoadI64(ablaUnsafeStringAddress("abcdefgh")) & 255
trusted fun readTwice(): int { val _first = readWord(); readWord() }
val value = #readTwice()
fun main: int = value
AB
fail() { echo "compile-eval-failure: $1" >&2; cat "$log" >&2; exit 1; }
args=(--diagnostic-format=legacy build "$out/main.ab" -o "$out/program" --no-cache)
expect_failure() {
    local expected=$1 status=0
    shift
    "$@" "${args[@]}" >"$log" 2>&1 || status=$?
    [[ $status == 1 ]] || fail "compiler exited $status"
    grep -Eq "^error\[E_EVAL_EXPRESSION\]: .*$expected" "$log" || fail "missing $expected"
    [[ $(grep -c '^error\[' "$log") == 1 ]] || fail 'cascaded diagnostics'
    grep -Fq "$out/${site:-main.ab:7:13}" "$log" || fail 'missing # site'
    if grep -Eq 'OOM|while evaluating|^JIT session error:|^note\[ct-jit\]' "$log"; then fail 'unexpected secondary explanation'; fi
}
# A 4 GiB addend across two sections reproduces JITLink's Delta32 failure
# regardless of mmap placement. The failing relocation is in read-only data.
# The interpreter then hits the unsupported intrinsic before the assembly.
if [[ $(uname -sm) == 'Linux x86_64' ]]; then
    cat >"$out/link.ab" <<'AB'
import "abla/compiler"
import "abla/runtime/scalar"
import "abla/unsafe/memory/raw"
#compilerGrant("trusted.native")
trusted noescape extern:"inline-assembly" fun assemblyVoid(template: string, constraints: string): void
trusted fun readWord(): int {
    val result = ablaRuntimeLoadI64(ablaUnsafeStringAddress("abcdefgh")) & 255
    assemblyVoid(".pushsection .rodata\n.long .text - . + 4294967296\n.popsection", "~{memory}")
    result
}
val value = #readWord()
fun main: int = value
AB
    (
        export ABLA_CACHE_DIR=$out/link-cache
        args[2]=$out/link.ab
        site=link.ab:11:13
        log=$out/link.log
        expect_failure 'link of .*status 125.*out of range of Delta32 fixup' "$compiler"
        log=$out/human.log
        args[0]=--diagnostic-format=human
        status=0
        "$compiler" "${args[@]}" >"$log" 2>&1 || status=$?
        [[ $status == 1 ]] || fail "compiler exited $status"
        grep -Fxq 'error[E_EVAL_EXPRESSION]: The code that runs during the build could not be loaded.' "$log" ||
            fail 'missing headline'
        grep -q '^reason: In graph .*out of range of Delta32 fixup' "$log" || fail 'missing LLVM reason'
        grep -Eq '^detail: link of abla_ct_.* unit [0-9]+ \(generation 1, status 125\)$' "$log" ||
            fail 'missing link details'
        if grep -q 'errno' "$log"; then fail 'invented errno'; fi
    )
fi
log=$out/directory.log
expect_failure 'generation directory creation .*status 145, errno 20' "$compiler"

# A successful fallback stays quiet, and a real user error at another site
# survives even when both were in the failed generation.
printf 'fun square(x: int): int = x * x\nfun main: int = #square(5)\n' >"$out/plain.ab"
log=$out/plain.log
"$compiler" build "$out/plain.ab" --no-cache -o "$out/plain" >"$log" 2>&1 || fail 'plain fallback failed'
[[ ! -s $log ]] || fail 'noisy successful fallback'
status=0
"$out/plain" || status=$?
[[ $status == 25 ]] || fail 'wrong interpreted result'
log=$out/both.log
sed '1i import "abla/process"' "$out/main.ab" >"$out/both.ab"
cat >>"$out/both.ab" <<'AB'
compile fun broken(): int {
    if (1 + 1 == 2) panic("independent user failure")
    0
}
val other = #broken()
AB
if "$compiler" --diagnostic-format=legacy build "$out/both.ab" --no-cache -o "$out/both" >"$log" 2>&1; then
    fail 'both failures disappeared'
fi
grep -q 'status 145' "$log" && grep -q '^error.*independent user failure' "$log" || fail 'lost an independent error'
[[ $(grep -c '^error\[' "$log") == 2 ]] || fail 'expected exactly two errors'

# Slow successful interpretation still needs an explanation. The same wait
# followed by a site error should only report the error. Check the trace so
# a failure before the sleep cannot satisfy the negative assertion.
(
    mkdir -p "$out/slow"
    echo 'compileCapabilities = ["trusted.native", "clock"]' >"$out/slow/abla.toml"
    cat >"$out/slow/main.ab" <<'AB'
import "abla/compiler"
import "abla/process/time"
import "abla/runtime/scalar"
import "abla/unsafe/memory/raw"
#compilerGrant("clock")
#compilerGrant("trusted.native")
trusted fun delayed(): int {
    sleep(1100)
    42
}
val value = #delayed()
fun main: int = value
AB
    log=$out/slow/success.log
    slow=(--diagnostic-format=legacy build "$out/slow/main.ab" --no-cache -o "$out/slow/program")
    "$compiler" "${slow[@]}" >"$log" 2>&1 || fail 'slow fallback failed'
    grep -Eq '^note: the .* site .* ran in the compile-time evaluator .*generation directory creation .*status 145' "$log" ||
        fail 'slow fallback lost its explanation'
    sed 's/^    42$/    ablaRuntimeLoadI64(ablaUnsafeStringAddress("abcdefgh")) \& 255/' "$out/slow/main.ab" >"$out/slow/failing.ab"
    log=$out/slow/failure.log
    slow[2]=$out/slow/failing.ab
    if ABLA_COMPILE_EVAL_TRACE=1 "$compiler" "${slow[@]}" >"$log" 2>&1; then fail 'slow error disappeared'; fi
    grep -Eq '^note\[ct-jit\]: interpreted at .*\([1-9][0-9]{3,} ms\)' "$log" || fail 'failed site did not wait'
    grep -Eq '^error\[E_EVAL_EXPRESSION\]: .*status 145' "$log" || fail 'lost slow site error'
    if grep -q '^note: the .* site .* ran in the compile-time evaluator' "$log"; then fail 'redundant slow note'; fi
)

# On Linux, target only the private object of this compiler's first unit.
# -D leaves the tracee with the wrapper's PID. Follow children only when
# faulting emission, so the read fault reaches the parent after all writes.
if [[ $(uname -s) == Linux ]] && command -v strace >/dev/null &&
    strace -o /dev/null -e inject=openat:error=EIO:when=999 true 2>/dev/null; then
    export ABLA_CACHE_DIR=$out/injected-cache
    payload=$compiler
    [[ ! -x $compiler.bin ]] || payload=$compiler.bin
    cat >"$out/inject" <<'SH'
#!/usr/bin/env bash
set -eu
object=$ABLA_CACHE_DIR/ct-units/$$-1/generation.units/unit0.o
trace=$1
shift
exec strace -D -qq -o "$trace" -P "$object" -e trace=open,openat "$@"
SH
    for code in 168 120 137; do
        log=$out/$code.log
        case $code in
            168) inject=(-f -e inject=open,openat:error=ENOSPC:when=1); expected='object write unit 0 .*status 168, errno 28';;
            120) inject=(-e inject=open,openat:error=EIO:when=1); expected='object read unit 0 .*status 120, errno 5';;
            137) inject=(-f -e inject=open,openat:error=EIO:signal=SIGKILL:when=1); expected='compiler unit 0 killed \(SIGKILL\) .*status 137';;
        esac
        expect_failure "$expected" bash "$out/inject" "$out/$code.trace" "${inject[@]}" "$payload"
        grep -Eq 'INJECTED|killed by SIGKILL' "$out/$code.trace" || fail "fault $code was not injected"
    done
else
    echo 'compile-eval-failure: object and signal faults skipped (need Linux strace injection)'
fi
echo 'compile-eval-failure: first failure at the # site, independent diagnostics preserved'
