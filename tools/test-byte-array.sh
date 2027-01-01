#!/usr/bin/env bash
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS
compiler=${1:-build/ablac}
cases=tests/cases/byte-array
out=build/byte-array
mkdir -p "$out"
for mode in interp jit auto; do
    ABLA_COMPILE_EVAL=$mode "$compiler" run "$cases/ok.ab"
done
"$compiler" build "$cases/ok.ab" -o "$out/ok"
ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/ok"
"$compiler" build "$cases/build.ab" -o "$out/driver"
"$out/driver"
node -e 'WebAssembly.instantiate(require("fs").readFileSync(process.argv[1])).then(({instance})=>{if(Number(instance.exports.exercise())!==0)process.exit(1)})' "$out/fixed.wasm"
if [[ $(uname -s) == Linux ]]; then
    "$compiler" build "$cases/library.ab" --emit shared-library -o "$out/libproof.so"
    "${CC:-cc}" "$cases/catch.c" -L"$out" -Wl,-rpath,"$PWD/$out" -lproof -o "$out/catch"
    ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/catch"
fi
for case in reject forge; do
    if "$compiler" check "$cases/$case.ab" >"$out/$case.log" 2>&1; then
        echo "accepted unsafe construction or storage access in $case" >&2
        exit 1
    fi
    grep -Eqi 'trusted|byteArray' "$out/$case.log" || exit 1
done
