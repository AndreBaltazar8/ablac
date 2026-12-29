#!/usr/bin/env bash
# Compare the compiler's built-in LLVM with the ordinary patched tools.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(realpath "${1:?expected a static compiler}")
reference=$(realpath "${2:?expected the reference LLVM bin directory}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$root"
export ABLA_SYSROOT=$root ABLA_STDLIB=$root/stdlib
# Duplicate LLVM command-line constructors abort even before main.
"$compiler" --version | grep -E '^ablac [0-9]+\.'
printf '#!/usr/bin/env bash\nexec %q --llvm-tool opt "$@"\n' "$compiler" >"$work/opt"
chmod +x "$work/opt"
OPT="$work/opt" tools/test-llvm-miscompiles.sh

# LLVMAnalysis must leave logarithms of binary128 constants for the target.
# The static compiler's own C runtime has no logf128.
cat >"$work/quad.ll" <<'IR'
target triple = "x86_64-unknown-linux-gnu"
declare fp128 @llvm.log.f128(fp128)
define fp128 @quad() {
  %v = call fp128 @llvm.log.f128(fp128 0xL00000000000000004000000000000000)
  ret fp128 %v
}
IR
"$work/opt" -passes=instcombine -S "$work/quad.ll" -o "$work/quad.opt.ll"
grep -Eq 'call fp128 @llvm.log.f128\(' "$work/quad.opt.ll" ||
    { echo "unexpected FP128 log folding" >&2; exit 1; }

ir=tests/cases/llvm-miscompiles/fdiv-zero-by-zero-times-value.ll
"$reference/opt" '-passes=default<O2>' -mtriple=x86_64-unknown-linux-gnu "$ir" -o "$work/expected.bc"
"$work/opt" '-passes=default<O2>' -mtriple=x86_64-unknown-linux-gnu "$ir" -o "$work/actual.bc"
cmp "$work/expected.bc" "$work/actual.bc"
flags=(-filetype=obj -relocation-model=pic -O2 --function-sections --data-sections --align-loops=32)
"$reference/llc" "${flags[@]}" "$work/expected.bc" -o "$work/expected.o"
"$compiler" --llvm-tool llc "${flags[@]}" "$work/expected.bc" -o "$work/actual.o"
cmp "$work/expected.o" "$work/actual.o"
"$compiler" build tests/cases/tour/01-hello.ab --offline --no-cache -o "$work/hello"
[[ $("$work/hello") == "Hello, Abla!" ]]
echo "compiler PGO: FP128, fdiv, tool output and hello passed"
if [[ -n ${3:-} ]]; then
    PATH="$work:$PATH" tools/test-repeat-codegen.sh "$compiler" "$3"
fi
