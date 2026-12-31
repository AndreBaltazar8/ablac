#!/usr/bin/env bash
# A build that needs an external tool which isn't on PATH says which one, where it looked and what to do (a source-built compiler run
# outside nix-shell), not only "native toolchain failed with status 127": the linker is forced external (ABLA_LINK_INPROCESS=0) and PATH
# is a directory with nothing in it.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case "$compiler" in /*) ;; */*) compiler="$project_root/$compiler" ;; esac
# The compiler is the launcher (a bash script, which an empty PATH can't start): its payload runs here.
[[ -x "$compiler.bin" ]] && compiler="$compiler.bin"
# The first external tool being missing with an empty PATH is shown on Linux only (macOS takes another route to its tools).
[[ $(uname -s) == Linux ]] || { echo "missing tool: skipped off Linux"; exit 0; }
output_directory="$project_root/build/missing-tool"
rm -rf "$output_directory"
mkdir -p "$output_directory/empty-path"
printf 'import "abla/io"\n\nfun main {\n    println("hi")\n}\n' > "$output_directory/hello.ab"

set +e
env PATH="$output_directory/empty-path" ABLA_LINK_INPROCESS=0 "$compiler" build "$output_directory/hello.ab" -o "$output_directory/hello" --no-cache \
    > "$output_directory/log" 2>&1
status=$?
set -e
[[ $status -ne 0 ]] || { echo "missing tool: the build with no tools on PATH succeeded" >&2; exit 1; }
tool=$(sed -n "s#^error\[E_NATIVE_TOOLCHAIN\]: native toolchain failed with status 127: \`\([^\`]*\)\` was not found (PATH is \`$output_directory/empty-path\`)\$#\1#p" "$output_directory/log")
[[ -n $tool ]] || { echo "missing tool: the error doesn't name the program and PATH:" >&2; cat "$output_directory/log" >&2; exit 1; }
grep -qF "help: this compiler runs \`$tool\`; run it inside \`nix-shell\`" "$output_directory/log" ||
    { echo "missing tool: no help for \`$tool\`:" >&2; cat "$output_directory/log" >&2; exit 1; }
echo "missing tool: the missing \`$tool\` is named with the PATH searched and a way out"

# env exists but the compiler driver it should start does not.
ln -s "$(command -v env)" "$output_directory/empty-path/env"
status=0
env PATH="$output_directory/empty-path" ABLA_LINK_INPROCESS=0 ABLA_LINK_DIRECT=0 "$compiler" build --fast \
    "$output_directory/hello.ab" -o "$output_directory/hello" --no-cache >"$output_directory/log" 2>&1 || status=$?
[[ $status == 1 ]] && grep -F '127: `clang` was not found' "$output_directory/log" &&
    grep -F 'install `clang`' "$output_directory/log" || { cat "$output_directory/log" >&2; exit 1; }
