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

# Native files. Instrument only the test copy so normal reads pay no counting cost.
"$compiler" build tests/cases/csv/file.ab -o "$out/file" --no-cache
(
    fixture=$(mktemp -d "$out/paths.XXXXXXXX")
    trap 'rm -rf "$fixture"' EXIT
    mkdir -p "$fixture/data" "$fixture/build/csv"
    printf 'sku,note\nA,ok\n' >"$fixture/rows.csv"
    cp "$fixture/rows.csv" "$fixture/data/"
    cp "$fixture/rows.csv" "$fixture/denied.csv"
    chmod 000 "$fixture/denied.csv"
    ln -s rows.csv "$fixture/linked.csv"
    ln -s data "$fixture/alias"
    (cd "$fixture" && ../file)
)
{
    echo 'import "abla/io"'
    echo 'import "abla/text"'
    cp stdlib/abla/fs/secure/reader.ab "$out/reader.ab"
    awk '
        /import ".*secure\/reader.ab"/ { print "import \"reader.ab\""; next }
        /val chunk = this.file.readChunk/ {
            print "            reads += 1"
            print "            if (reads == closeBefore) this.file.close()"
        }
        { print }
        /val result = this.scan.nextRow/ { print "            scanned += this.scan.offset - begin" }
    ' stdlib/abla/csv/file/entry.ab
    cat tests/cases/csv/refill.ab
} >"$out/refill.ab"
"$compiler" build "$out/refill.ab" --fast -o "$out/refill" --no-cache
"$out/refill"
