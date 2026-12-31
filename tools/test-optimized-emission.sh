#!/usr/bin/env bash
# An LLVM error diagnostic can accompany a successful return and a partial object.
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS ABLA_LLVM_OUT_OF_PROCESS ABLA_CODEGEN_INPROCESS
compiler=${1:?compiler}
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$PWD/build"
export ABLA_DEBUG=0
out=$(mktemp -d "$PWD/build/optimized-emission.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
fail() { cat "$out/err" >&2; echo "optimized emission: $*" >&2; exit 1; }
cat >"$out/main.ab" <<'AB'
trusted noescape extern:"inline-assembly" fun op(template: string, constraints: string): void
trusted fun main: int {
    op("no_such_operation", "")
    42
}
AB
sed 's/trusted fun main/@export("demo") trusted fun demo()/' "$out/main.ab" >"$out/lib.ab"
refuse() {
    local name=$1 source=$2 rc=0
    shift 2
    export ABLA_CACHE_DIR="$out/cache-$name"
    "$compiler" build "$out/$source.ab" "$@" -o "$out/$name" >"$out/stdout" 2>"$out/err" || rc=$?
    [[ $rc == 1 && ! -s $out/stdout && ! -e $out/$name && ! -e $out/$name.o && ! -e $out/$name.abi.json ]] ||
        fail "$name status $rc or left output"
    grep -Fq no_such_operation "$out/err" || fail "$name lost assembler diagnostic"
    if [[ -d $ABLA_CACHE_DIR ]] && [[ -n $(find "$ABLA_CACHE_DIR" -name '*.o' -print -quit) ]]; then
        fail "$name cached a failed object"
    fi
}
refuse executable main
refuse object main --emit object
refuse archive lib --emit static-library
refuse shared lib --emit shared-library
ABLA_LLVM_OUT_OF_PROCESS=1 refuse isolated main
if [[ ${2:-} == static ]]; then
    # A real release split. Also exercise the workers directly, even on a
    # single-core machine or when the packaged runtime changes the split.
    sed '/^fun main: int {/a\
    badInstruction()
' "$root/tests/cases/modules/http-event.ab" >"$out/split.ab"
    head -1 "$out/main.ab" >>"$out/split.ab"
    echo 'trusted fun badInstruction() { op("no_such_operation", "") }' >>"$out/split.ab"
    ABLA_COMPILER_MEMORY_TRACE=1 refuse parts split
    cat >"$out/bad.ll" <<'IR'
target triple = "x86_64-unknown-linux-gnu"
define i32 @main() {
  call void asm sideeffect "no_such_operation", ""()
  ret i32 0
}
IR
    # Assembly output doesn't assemble the mnemonic. A bad register
    # constraint diagnoses the error before the assembly printer instead.
    sed 's/call void asm sideeffect .*$/%a = call i32 asm sideeffect "", "={nonexistent_register}"()/' "$out/bad.ll" >"$out/reg.ll"
    bc=$out/bad.bc
    "$compiler" --llvm-tool opt -passes=verify "$out/bad.ll" -o "$bc"
    "$compiler" --aot-plan "$bc" 2
    worker() {
        local file=$1 diagnostic=$2 rc=0
        shift 2
        "$compiler" "$@" >"$out/stdout" 2>"$out/err" || rc=$?
        [[ $rc == 1 && ! -e $file ]] && grep -Fq "$diagnostic" "$out/err" || fail "$file worker status $rc or left output"
    }
    worker "$out/part.o" no_such_operation --emit-object "$bc" "$out/part.o" 1
    worker "$out/unit.o" no_such_operation --aot-object "$bc" "$out/unit.o" "$bc.plan" 1
    worker "$out/llc.o" no_such_operation --llvm-tool llc -filetype=obj "$bc" -o "$out/llc.o"
    worker "$out/llc.s" nonexistent_register --llvm-tool llc -filetype=asm "$out/reg.ll" -o "$out/llc.s"
else
    ABLA_CODEGEN_INPROCESS=0 ABLA_LLVM_OUT_OF_PROCESS=1 refuse external main
fi
# .warning and a valid template must each still produce usable output.
sed 's/no_such_operation/.warning \\"kept warning\\"/' "$out/main.ab" >"$out/good.ab"
"$compiler" build "$out/good.ab" --emit object -o "$out/valid.o" >"$out/stdout" 2>"$out/err" || fail "warning rejected"
grep -q 'kept warning' "$out/err" && [[ -s $out/valid.o ]] || fail "lost warning or object"
echo 'optimized emission: ok'
