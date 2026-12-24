#!/usr/bin/env bash
# `--wasm-imports` lists a Wasm module's imports, and an abla.toml `wasmHostImports` list makes any import it does not
# cover a warning (an extern nothing defines links as an import of module env).
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/wasm-imports"
mkdir -p "$out"
cd "$project_root"

build() {
    "$compiler" build tests/cases/wasm-imports/build.ab -o "$out/driver" --fast "$@" 2>&1 \
        && "$out/driver" 2>&1
}

# The warning: the manifest lists the host's imports and leaves env.env_log out.
build >"$out/warn.txt"
grep -q 'warning: .*imports env.env_log, which wasmHostImports' "$out/warn.txt" || { cat "$out/warn.txt"; exit 1; }
if grep -q 'imports host.now_millis\|imports wasi_snapshot_preview1' "$out/warn.txt"; then
    cat "$out/warn.txt"; echo "listed imports must not warn"; exit 1
fi

# The report lists every import, listed or not.
build --wasm-imports >"$out/report.txt"
for entry in env.env_log host.now_millis wasi_snapshot_preview1.fd_write; do
    grep -q "note:   $entry\$" "$out/report.txt" || { cat "$out/report.txt"; echo "missing $entry"; exit 1; }
done

# Without a wasmHostImports list and without the flag, a build says nothing.
rm -rf -- "${out:?}/plain"
cp -r tests/cases/wasm-imports "$out/plain"
sed -i '/^wasmHostImports/d' "$out/plain/abla.toml"
# (The copy is a whole package: its build file's paths are read against itself and stay inside it, decision #91 A.)
"$compiler" build build/wasm-imports/plain/build.ab -o "$out/plain-driver" --fast >"$out/plain.txt" 2>&1
"$out/plain-driver" >>"$out/plain.txt" 2>&1
if grep -q 'imports\|warning' "$out/plain.txt"; then cat "$out/plain.txt"; echo "unexpected note"; exit 1; fi
# A person building into a terminal gets one actionable note. A pipe
# (including the plain build above) stays quiet without --wasm-imports.
if command -v script >/dev/null && [[ $(uname -s) == Linux ]]; then
    printf -v command '%q ' "$compiler" build build/wasm-imports/plain/build.ab -o "$out/plain-driver" --fast
    script -qec "$command" /dev/null </dev/null >"$out/terminal.txt"
    if [[ $(grep -c '^note: .* imports .*by module and field' "$out/terminal.txt") != 1 ]]; then
        cat "$out/terminal.txt"; echo "expected one import note"; exit 1
    fi
    for entry in env.env_log host.now_millis wasi_snapshot_preview1.fd_write; do
        grep '^note: ' "$out/terminal.txt" | grep -F "$entry" >/dev/null || { cat "$out/terminal.txt"; exit 1; }
    done
fi
echo "wasm-imports ok"
