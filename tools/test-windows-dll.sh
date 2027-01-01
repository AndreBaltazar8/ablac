#!/usr/bin/env bash
# A DLL built from Abla (`--emit shared-library --target x86_64-windows`) on Linux, linked by lld-link with no clang: it must
#   - export what the source exports and nothing else;
#   - import only what tools/windows-imports-allowlist.txt allows, and no C runtime under any name;
#   - be byte for byte the same when built again;
#   - run under Wine, when Wine is installed, loaded by another Abla program that calls it from one thread and from several
#     (tests/cases/windows-dll), whose panic ends the program with 101.
# An ARM64 DLL is built and its exports checked; nothing here runs it.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/windows-dll
rm -rf "$out"
mkdir -p "$out"
fail() { echo "windows-dll: $1" >&2; exit 1; }
for tool in lld-link llvm-readobj; do
    command -v "$tool" > /dev/null || { echo "windows-dll: skipped ($tool is not installed)"; exit 0; }
done
library() { # OUTPUT [OPTION...]: builds the library
    local output=$1
    shift
    mkdir -p "$(dirname "$output")"
    "$compiler" build tests/cases/windows-dll/library.ab --emit shared-library -o "$output" --no-cache "$@" > "$output.log" 2>&1 ||
        { cat "$output.log" >&2; fail "$output did not build"; }
}
check() { # DLL: its exports and imports
    local exports imports allowed dll function
    exports=$(llvm-readobj --coff-exports "$1" | awk '/^ *Name:/ { print $2 }' | LC_ALL=C sort | tr '\n' ' ')
    [[ $exports == 'add_two bad measure work ' ]] || fail "$1 exports: $exports"
    allowed=$(grep -v '^#' tools/windows-imports-allowlist.txt | grep -v '^$')
    imports=$(llvm-readobj --coff-imports "$1" | awk '/^ *Name:/ { dll = $2 } /^ *Symbol:/ { print dll, $2 }')
    [[ -n $imports ]] || fail "$1 imports nothing"
    while read -r dll function; do
        grep -qixF -- "$dll $function" <<< "$allowed" || fail "$1 imports $dll $function, which tools/windows-imports-allowlist.txt does not allow"
    done <<< "$imports"
}
"$compiler" build tests/cases/windows-dll/loader.ab --target x86_64-windows --fast --no-cache -o "$out/loader.exe" > "$out/loader.log" 2>&1 ||
    { cat "$out/loader.log" >&2; fail 'the loader did not build'; }
cat > "$out/expected" <<'END'
add_two 42
call 1: 3378005
work 3378005
call 2: 3378006
work 3378006
measure 1289000 1289000 1289000
addTwo is not exported
addTwo -1
END
ran=0
for profile in fast optimized; do
    options=(--target x86_64-windows)
    [[ $profile == optimized ]] || options+=(--fast)
    directory=$out/$profile
    library "$directory/library.dll" "${options[@]}"
    check "$directory/library.dll"
    cp "$out/loader.exe" "$directory/"
    code=0
    (cd "$directory" && "$root/tools/windows/wine-run.sh" ./loader.exe > actual 2> errors) || code=$?
    [[ $code != 125 ]] || continue
    cmp -s "$out/expected" "$directory/actual" ||
        { diff "$out/expected" "$directory/actual" >&2 || true; cat "$directory/errors" >&2; fail "$profile: the program that loads the library printed something else"; }
    [[ $code == 101 ]] || fail "$profile: exit status $code, not the panic's 101"
    grep -q 'index 7 out of bounds' "$directory/errors" || { cat "$directory/errors" >&2; fail "$profile: the library's panic was not printed"; }
    ran=$((ran + 1))
done
cp "$out/optimized/library.dll" "$out/first.dll"
library "$out/optimized/library.dll" --target x86_64-windows
cmp "$out/first.dll" "$out/optimized/library.dll" || fail 'the same source gave another DLL'
library "$out/arm64/library.dll" --target aarch64-windows
check "$out/arm64/library.dll"
echo "windows-dll: x86-64 and ARM64 libraries export what the source does and need no C runtime; $ran of 2 run under Wine, one thread and several"
