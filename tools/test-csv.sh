#!/usr/bin/env bash
# The same CSV records and exact failures under #, natively and in WebAssembly.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$(dirname "$0")/.."
out=build/csv
mkdir -p "$out"
for tier in interp jit auto; do
    flags=(--fast)
    if [[ $tier == auto ]]; then flags=(); fi
    ABLA_COMPILE_EVAL=$tier "$compiler" build tests/cases/csv/main.ab -o "$out/$tier" "${flags[@]}" --no-cache
    "$out/$tier" || { echo "CSV $tier: case $? failed (100 + case under #)" >&2; exit 1; }
done
"$compiler" build tests/cases/csv/build.ab -o "$out/driver" --no-cache
"$out/driver"
node -e '
for (const path of process.argv.slice(1)) {
    const module = new WebAssembly.Module(require("fs").readFileSync(path));
    const unexpected = () => { throw Error(path + ": unexpected write or exit"); };
    const host = { abla_host: { write: unexpected, exit: unexpected } };
    const status = new WebAssembly.Instance(module, host).exports.check();
    if (Number(status) !== 0) throw Error(path + ": CSV case " + status);
}
' "$out/csv.wasm" "$out/csv-dev.wasm"
echo "CSV corpus passed under # (interp, jit, auto), native and Wasm (fast and release)"
