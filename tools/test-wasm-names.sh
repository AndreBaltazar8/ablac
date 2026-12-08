#!/usr/bin/env bash
# `build --wasm-names` (and ABLA_WASM_NAMES=1) keeps a WebAssembly module's name section so a profiler or a stack names its functions; the module's other
# sections, the code section among them, are the same bytes as a release build's, and a build without the flag has no name section (so the default is
# unchanged). Two builds with the flag give the same bytes.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
# (Under the project: a build program reads and writes only there.)
out=build/wasm-names
rm -rf "$out"
mkdir -p "$out"
mkdir "$out/tools"
export WASM_NAMES_REAL_OPT
WASM_NAMES_REAL_OPT=$(command -v wasm-opt)
export WASM_NAMES_OPT_ARGUMENTS="$root/$out/wasm-opt.arguments"
cat > "$out/tools/wasm-opt" <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >> "$WASM_NAMES_OPT_ARGUMENTS"
exec "$WASM_NAMES_REAL_OPT" "$@"
WRAPPER
chmod +x "$out/tools/wasm-opt"
export WASM_NAMES_REAL_CLANG
WASM_NAMES_REAL_CLANG=$(command -v clang)
export WASM_NAMES_CLANG_ARGUMENTS="$root/$out/clang.arguments"
cat > "$out/tools/clang" <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
for argument; do
    if [[ $argument == --target=wasm32-* ]]; then
        printf '%s\n' "$@" >> "$WASM_NAMES_CLANG_ARGUMENTS"
        break
    fi
done
exec "$WASM_NAMES_REAL_CLANG" "$@"
WRAPPER
chmod +x "$out/tools/clang"
export PATH="$root/$out/tools:$PATH"
build() { # <mode> <output> [flags...]
    local mode=$1 output=$2
    shift 2
    cat > "$out/$mode.build.ab" <<DRIVER
import "abla/wasm/build"
val built = #wasmBuildModule("crash", "$root/tests/cases/wasm-backtrace/crash.ab", "$root/$output", false, false)
fun main: int = if (built) 0 else 1
DRIVER
    "$compiler" build "$out/$mode.build.ab" -o "$out/$mode.driver" --no-cache "$@" > "$out/$mode.log" 2>&1 ||
        { cat "$out/$mode.log" >&2; echo "wasm names: the $mode build failed" >&2; exit 1; }
}
build plain "$out/plain.wasm"
grep -Fxq -- '-O3' "$WASM_NAMES_OPT_ARGUMENTS"
grep -Fxq -- '--skip-pass=inlining-optimizing' "$WASM_NAMES_OPT_ARGUMENTS" ||
    { echo 'wasm names: release Binaryen ran the optimizing inliner' >&2; exit 1; }
grep -Fxq -- '-flto' "$WASM_NAMES_CLANG_ARGUMENTS"
if ! grep -Fxq -- '-O1' "$WASM_NAMES_CLANG_ARGUMENTS" ||
    grep -Eq -- '^(-O2|-O3|-msimd128)$' "$WASM_NAMES_CLANG_ARGUMENTS"; then
    echo 'wasm names: expected the default Clang O1 pipeline without SIMD128' >&2
    exit 1
fi
build names "$out/names.wasm" --wasm-names
node tests/cases/wasm-names/check.mjs "$out/plain.wasm" "$out/names.wasm"
cp "$out/names.wasm" "$out/names-first.wasm"
build again "$out/names.wasm" --wasm-names
cmp -s "$out/names-first.wasm" "$out/names.wasm" || { echo "wasm names: two builds differ" >&2; exit 1; }
# (The module is named after its file: the same path.)
rm -f "$out/names.wasm"
ABLA_WASM_NAMES=1 build environment "$out/names.wasm"
cmp -s "$out/names-first.wasm" "$out/names.wasm" || { echo "wasm names: ABLA_WASM_NAMES=1 differs from --wasm-names" >&2; exit 1; }
: > "$WASM_NAMES_CLANG_ARGUMENTS"
build simd "$out/simd.wasm" --wasm-simd128
grep -Fxq -- '-msimd128' "$WASM_NAMES_CLANG_ARGUMENTS" ||
    { echo 'wasm names: --wasm-simd128 did not reach the Wasm release build' >&2; exit 1; }
for level in 1 2 3; do
    : > "$WASM_NAMES_CLANG_ARGUMENTS"
    build "level-$level" "$out/level-$level.wasm" --wasm-opt-level "$level"
    grep -Fxq -- "-O$level" "$WASM_NAMES_CLANG_ARGUMENTS" ||
        { echo "wasm names: --wasm-opt-level $level did not reach Clang" >&2; exit 1; }
done
if "$compiler" build --wasm-opt-level 4 > "$out/bad-level.log" 2>&1; then
    echo 'wasm names: accepted an invalid --wasm-opt-level' >&2
    exit 1
fi
grep -Fq -- '--wasm-opt-level expects 1, 2, or 3' "$out/bad-level.log"
echo 'wasm names: the name section only with --wasm-names, the other sections unchanged'
