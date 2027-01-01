#!/usr/bin/env bash
# A build that needs an external tool which isn't on PATH says which one, where it looked and what to do (a source-built compiler run
# outside nix-shell), not only "native toolchain failed with status 127": the linker is forced external (ABLA_LINK_INPROCESS=0) and PATH
# is a directory with nothing in it.
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS # Exercise the external optimizer too.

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

# The compiler driver is missing, and so is `env`: the variables a tool needs are set by the compiler (Windows has no `env`).
status=0
env PATH="$output_directory/empty-path" ABLA_LINK_INPROCESS=0 ABLA_LINK_DIRECT=0 "$compiler" build --fast \
    "$output_directory/hello.ab" -o "$output_directory/hello" --no-cache >"$output_directory/log" 2>&1 || status=$?
[[ $status == 1 ]] && grep -F '127: `clang` was not found' "$output_directory/log" &&
    grep -F 'install `clang`' "$output_directory/log" || { cat "$output_directory/log" >&2; exit 1; }

fail() { echo "missing tool: $1" >&2; cat "$output_directory/log" >&2; exit 1; }

# A release WebAssembly build that stops for a missing tool says what builds without it.
status=0
env PATH="$output_directory/empty-path" "$compiler" build "$output_directory/hello.ab" --target wasm32-wasi -o "$output_directory/hello.wasm" --no-cache \
    >"$output_directory/log" 2>&1 || status=$?
[[ $status == 1 ]] && grep -qF 'help: `--fast` builds this target without clang and wasm-opt' "$output_directory/log" ||
    fail "no way out for a WebAssembly build without its tools"

# Each package command that needs Git says that Git is missing, not that the repository is wrong.
mkdir -p "$output_directory/project"
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$output_directory/project/abla.toml"
printf 'import github("owner/dep")\n\nfun main {}\n' > "$output_directory/project/main.ab"
for arguments in "update --project $output_directory/project" "info owner/dep" "add owner/dep --project $output_directory/project" \
    "add owner/dep --tag v1 --project $output_directory/project"; do
    status=0
    env PATH="$output_directory/empty-path" ABLA_PACKAGE_CACHE="$output_directory/packages" "$compiler" package $arguments \
        >"$output_directory/log" 2>&1 || status=$?
    [[ $status == 1 ]] && grep -qF 'Git was not found. Install it from https://git-scm.com/downloads' "$output_directory/log" ||
        fail "package $arguments does not say that git is missing"
done
echo "missing tool: a missing git and the tools of a WebAssembly build are named with what to do"

# linuxExecutablePath passes explicit paths through, even for a missing program.
# Force the external route even for a compiler carrying its own opt and llc.
tools="$output_directory/llvm"
mkdir "$tools"
check_override() {
    local tool=$1 reason=$2 status=0
    env ABLA_LLVM_TOOLS="$tools" ABLA_LLVM_OUT_OF_PROCESS=1 ABLA_CODEGEN_INPROCESS=0 \
        "$compiler" build "$output_directory/hello.ab" -o "$output_directory/hello" --no-cache \
        >"$output_directory/log" 2>&1 || status=$?
    [[ $status == 1 && ! -e "$output_directory/hello" ]] || fail "$tool did not stop the build"
    grep -Fq "\`$tools/$tool\` $reason" "$output_directory/log" || fail "wrong override error for $tool"
}
check_override opt 'was not found'
grep -qF ABLA_LLVM_TOOLS "$output_directory/log" || fail "missing LLVM directory hint"
touch "$tools/opt"
check_override opt 'is not executable'
rm "$tools/opt"
if command -v opt >/dev/null; then
    ln -s "$(command -v opt)" "$tools/opt"
    check_override llc 'was not found'
    rm "$tools/opt"
fi

# Run the actual launcher with an isolated PATH, including tools for targets
# that cannot be linked on this host. Optional discovery probes remain optional.
cp "$project_root/src/native_tool.ab" "$output_directory/"
cat >"$output_directory/driver.ab" <<'ABLA'
import "native_tool.ab"
import "abla/io"
import "abla/process/arguments"
import "abla/sys/linux/process"

fun main {
    val cmd = linuxCommand(processArgument(0))
    if (processArgument(0) == "gcc" || processArgument(0) == "xcrun" || processArgument(0) == "llvm-config") {
        print(bootstrapToolQuery(cmd))
        return
    }
    val status = bootstrapRunTool(cmd)
    print("$status" + bootstrapToolStatusSuffix(status))
}
ABLA
"$compiler" build --fast "$output_directory/driver.ab" -o "$output_directory/driver"
missing_path() {
    local name=$1
    shift
    env PATH="$output_directory/empty-path" "$output_directory/driver" "$@" >"$output_directory/log" 2>&1
    grep -qF "\`$name\` was not found (PATH is \`$output_directory/empty-path\`)" "$output_directory/log" ||
        fail "missing PATH error for $name"
}
for tool in opt llc clang ld.lld lld-link wasm-ld wasm-opt llvm-extract llvm-ar llvm-objcopy \
            dsymutil strip codesign xcodebuild cp llvm-config gcc xcrun; do
    missing_path "$tool" "$tool"
done
env ABLA_MACOS_CLANG="$tools/clang" "$output_directory/driver" "$tools/clang" >"$output_directory/log" 2>&1
grep -qF ABLA_MACOS_CLANG "$output_directory/log" || fail "missing macOS clang override hint"
for name in opt llc llvm-objcopy clang; do
    "$output_directory/driver" "$tools/$name" >"$output_directory/log" 2>&1
    grep -qF "\`$tools/$name\` was not found" "$output_directory/log" || fail "missing path for $name"
done
touch "$output_directory/empty-path/clang"
env PATH="$output_directory/empty-path" "$output_directory/driver" clang >"$output_directory/log" 2>&1
grep -qF '127: `clang` is not executable' "$output_directory/log" || fail "non-executable clang"
# A real tool can return either status itself. Do not invent a lookup failure.
for code in 126 127; do
    printf '#!/bin/sh\nexit %s\n' "$code" >"$tools/opt"
    chmod +x "$tools/opt"
    env PATH="$tools" "$output_directory/driver" opt >"$output_directory/log" 2>&1
    grep -qx "$code" "$output_directory/log" || fail "tool exit $code mistaken for a lookup failure"
done

# A release WebAssembly module goes through clang and wasm-opt, each with a variable of its own. With no `env` on PATH both must start
# and get it. Stand-ins note what they were given, then run the real tool.
real_clang=$(command -v clang || true)
real_opt=$(command -v wasm-opt || true)
if [[ -z $real_clang || -z $real_opt ]]; then
    echo "missing tool: the tools' variables are not checked (clang or wasm-opt is not installed)"
    exit 0
fi
shell=$(command -v bash)
stand_ins="$output_directory/stand-ins"
mkdir "$stand_ins"
for tool in opt llc ld.lld wasm-ld llvm-extract llvm-ar cp; do
    found=$(command -v "$tool" || true)
    [[ -z $found ]] || ln -s "$found" "$stand_ins/$tool"
done
stand_in() {
    printf '#!%s\nprintf "%%s\\n" "%s=[${%s-unset}]" >> "%s"\nexport PATH="%s"\nexec "%s" "$@"\n' \
        "$shell" "$2" "$2" "$output_directory/given" "$PATH" "$3" > "$stand_ins/$1"
    chmod +x "$stand_ins/$1"
}
stand_in clang NIX_HARDENING_ENABLE "$real_clang"
stand_in wasm-opt BINARYEN_CORES "$real_opt"
env PATH="$stand_ins" NIX_HARDENING_ENABLE=fortify BINARYEN_CORES=77 "$compiler" build "$output_directory/hello.ab" \
    --target wasm32-wasi -o "$output_directory/hello.wasm" --no-cache > "$output_directory/log" 2>&1 ||
    fail "a release WebAssembly build without \`env\` on PATH failed"
grep -qxF 'NIX_HARDENING_ENABLE=[]' "$output_directory/given" || fail "clang got $(grep NIX "$output_directory/given")"
grep -qxE 'BINARYEN_CORES=\[[1-9][0-9]?\]' "$output_directory/given" && ! grep -qF '[77]' "$output_directory/given" ||
    fail "wasm-opt got $(grep BINARYEN "$output_directory/given")"
echo "missing tool: clang and wasm-opt get their variables with no \`env\` on PATH"
