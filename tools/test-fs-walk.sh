#!/usr/bin/env bash
set -euo pipefail
host=$(uname -s)
[[ $host == Linux || $host == Darwin ]] || exit 0
root=$(cd "$(dirname "$0")/.." && pwd)
compiler=${1:-build/ablac}
out=$(mktemp -d)
trap 'chmod 700 "$out/restricted/a" 2>/dev/null || true; rm -rf "$out"' EXIT
mkdir -p "$out"/{probe/dir,tree/a,changes/a,budget/a,deep,wide,restricted/a}
printf abc >"$out/probe/dir/file"
ln -s dir "$out/probe/link"
ln -s .. "$out/tree/a/back"
ln -s absent "$out/tree/dangling"
touch "$out"/{tree/.hidden,tree/Z,tree/a/z,tree/a.txt,tree/é,tree/ø,changes/b,changes/c,changes/d,replacement,budget/a/b,budget/a/c,budget/z,deep/z,restricted/b}
touch "$out"/wide/{1000..1999}
mkdir -p "$out/deep$(printf '/a%.0s' {1..256})"
chmod 000 "$out/restricted/a"
set --
if (( EUID != 0 )); then set -- denied; fi
"$compiler" build tests/cases/fs-walk/main.ab --fast -o "$out/check"
(
    cd "$out"
    # The depth limit keeps 256 parents open. Some Mac shells start at 256 descriptors.
    limit=$(ulimit -Sn)
    if [[ $limit != unlimited && $limit -lt 320 ]]; then ulimit -Sn 320; fi
    ABLA_MAX_SECONDS=60 "$root/tools/run-limited.sh" ./check "$@"
)
if [[ $host == Darwin ]]; then
    # Compare walker metadata to Path.linkInfo on both Mac architectures.
    "$compiler" build tests/cases/modules/fs-walk.ab -o "$out/metadata"
    (cd "$out" && ABLA_MAX_SECONDS=60 "$root/tools/run-limited.sh" ./metadata)
    exit 0
fi
if command -v qemu-aarch64 >/dev/null; then
    "$compiler" build tests/cases/modules/fs-walk.ab --target aarch64-linux --fast -o "$out/arm"
    (cd "$out" && timeout 60 qemu-aarch64 ./arm)
fi
if command -v node >/dev/null; then
    "$compiler" build tests/cases/fs-walk/unsupported.ab --target wasm32-wasi --fast -o "$out/check.wasm"
    node --no-warnings -e '
        const wasi = new (require("node:wasi").WASI)({ version: "preview1" })
        const moduleBytes = require("node:fs").readFileSync(process.argv[1])
        const program = new WebAssembly.Module(moduleBytes)
        process.exit(wasi.start(new WebAssembly.Instance(program, wasi.getImportObject())))
    ' "$out/check.wasm"
fi
