#!/usr/bin/env bash
# abla/llvm/orc and abla/llvm/aot are trusted-only (decision #192 A): they compile and run native code, or hand LLVM
# objects to native code that frees them, which is the power of an extern:"c" declaration. Checked here:
#   - the marks: every function of the two modules that is not private carries `@__abla_trusted_only("error...")`, and
#     every extern:"c" declaration in them is private;
#   - refused: tests/cases/trusted-only/llvm-modules.ab calls them from code that is not trusted (and makes the
#     private main-call record, which would hand the thread running main any address); each call is
#     native.trust:<name> and a raw declaration is name.private;
#   - the native handles of a session and a generation (jit, dylib, holds, tracker, hold) are trusted fields: code
#     that is not trusted reads none of them, nor changes holds through a read (tests/cases/trusted-only/llvm-fields.ab,
#     a session from a trusted function); status stays readable;
#   - accepted: the same session calls in a trusted function (tests/cases/trusted-only/llvm-trusted.ab) build and run.
# A dependency's use needs the root's trusted.native line: tools/test-package-trusted-grants.sh (case orc).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/llvm-trusted-only
rm -rf "$out"
mkdir -p "$out"
fail() { echo "llvm trusted-only: $1" >&2; exit 1; }

marked=0
for module in stdlib/abla/llvm/orc/entry.ab stdlib/abla/llvm/aot/entry.ab; do
    unmarked=$(awk '/^(trusted |noescape |inline )*fun / && previous !~ /^@__abla_trusted_only\("error/ { print FNR": "$0 }
        { previous = $0 }' "$module")
    [[ -z $unmarked ]] || fail "$module: not trusted-only: $(head -3 <<< "$unmarked")"
    public_externs=$(grep -nE '^(trusted |noescape )*extern' "$module" || true)
    [[ -z $public_externs ]] || fail "$module: a raw declaration is not private: $(head -3 <<< "$public_externs")"
    marked=$((marked + $(grep -c '^@__abla_trusted_only("error' "$module")))
done
[[ $marked -ge 30 ]] || fail "only $marked marked declarations"

build() {
    status=0
    "$compiler" build "tests/cases/trusted-only/$1.ab" -o "$out/$1" --fast --no-cache > "$out/$1.log" 2>&1 || status=$?
}
build llvm-modules
[[ $status != 0 ]] || fail "llvm-modules built"
for what in llvmHostCpuName llvmOrcCreateSession LlvmOrcSession.addText LlvmOrcSession.lookup LlvmOrcGeneration.remove \
    LlvmOrcSession.close llvmOrcRunFile llvmAotEmitObjectFile; do
    grep "detail: native.trust:$what\($\|@\|:\)" "$out/llvm-modules.log" > /dev/null ||
        fail "llvm-modules: $what is not refused: $(head -4 "$out/llvm-modules.log")"
done
for what in LLVMContextDispose LLVMContextCreate LlvmOrcMainCall; do
    grep "detail: name.private:$what:" "$out/llvm-modules.log" > /dev/null ||
        fail "llvm-modules: $what is not private: $(head -4 "$out/llvm-modules.log")"
done
build llvm-fields
[[ $status != 0 ]] || fail "llvm-fields built"
for what in LlvmOrcSession.holds LlvmOrcSession.dylib LlvmOrcSession.jit LlvmOrcGeneration.tracker LlvmOrcGeneration.hold; do
    grep "detail: native.trust:$what\($\|@\|:\)" "$out/llvm-fields.log" > /dev/null ||
        fail "llvm-fields: $what is not refused: $(head -4 "$out/llvm-fields.log")"
done
! grep "native.trust:[A-Za-z]*\.status" "$out/llvm-fields.log" > /dev/null || fail "llvm-fields: a status read was refused"
# Every error has to be accounted for by one of the expected field refusals.
[[ $(grep -c '^error' "$out/llvm-fields.log") == $(grep -c '^detail: native.trust:LlvmOrc\(Session\|Generation\)\.' "$out/llvm-fields.log") ]] ||
    fail "llvm-fields: other errors: $(head -6 "$out/llvm-fields.log")"
build llvm-trusted
[[ $status == 0 ]] || fail "llvm-trusted was refused: $(head -4 "$out/llvm-trusted.log")"
! grep -q 'native.trust' "$out/llvm-trusted.log" || fail "llvm-trusted warned: $(head -3 "$out/llvm-trusted.log")"
[[ $("$out/llvm-trusted") == '7 0 0 0' ]] || fail "llvm-trusted printed $("$out/llvm-trusted" 2>&1 | head -2)"
echo "llvm trusted-only: $marked declarations of abla/llvm/orc and abla/llvm/aot need trusted code, their externs are private"
