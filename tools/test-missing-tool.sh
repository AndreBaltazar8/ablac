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

# A release WebAssembly build needs opt and wasm-ld, which the static compiler carries, but neither clang nor wasm-opt: without
# wasm-opt it says so and builds.
mkdir "$output_directory/wasm-path"
for tool in opt llc wasm-ld llvm-extract; do
    if command -v "$tool" > /dev/null; then ln -s "$(command -v "$tool")" "$output_directory/wasm-path/$tool"; fi
done
env PATH="$output_directory/wasm-path" "$compiler" build "$output_directory/hello.ab" --target wasm32-wasi -o "$output_directory/hello.wasm" --no-cache \
    >"$output_directory/log" 2>&1 || fail "a WebAssembly build needs more than opt and wasm-ld"
[[ -s $output_directory/hello.wasm && $(grep -c 'note: `wasm-opt` was not found, so .*hello.wasm is 15 to 25% larger' "$output_directory/log") == 1 ]] ||
    fail "no one line about the missing wasm-opt"
if command -v node > /dev/null; then
    [[ $(node --no-warnings --input-type=module -e '
        import { WASI } from "node:wasi"; import { readFileSync } from "node:fs"
        const wasi = new WASI({ version: "preview1", returnOnExit: true })
        const { instance } = await WebAssembly.instantiate(readFileSync(process.argv[1]), wasi.getImportObject())
        process.exitCode = wasi.start(instance)' "$output_directory/hello.wasm") == hi ]] || fail "the module built without wasm-opt does not run"
fi
# A threaded module needs wasm-opt for its stack check.
status=0
env PATH="$output_directory/wasm-path" "$compiler" build "$output_directory/hello.ab" --target wasm32-wasi-threads -o "$output_directory/threads.wasm" --no-cache \
    >"$output_directory/log" 2>&1 || status=$?
[[ $status == 1 ]] && grep -qF 'error[E_BUILD_WASM_OPT_VERSION]' "$output_directory/log" || fail "a threaded module built without wasm-opt"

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
echo "missing tool: a missing git is named with what to do, and WebAssembly builds without clang and wasm-opt"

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

# wasm-opt, which optimizes a release WebAssembly module, gets a variable of its own. With no `env` on PATH it must start and get it, and
# clang is not run. A stand-in notes what it was given, then runs the real tool.
real_opt=$(command -v wasm-opt || true)
if [[ -z $real_opt ]]; then
    echo "missing tool: the variable of wasm-opt is not checked (it is not installed)"
    exit 0
fi
shell=$(command -v bash)
stand_ins="$output_directory/stand-ins"
mkdir "$stand_ins"
for tool in opt llc ld.lld wasm-ld llvm-extract llvm-ar cp; do
    found=$(command -v "$tool" || true)
    [[ -z $found ]] || ln -s "$found" "$stand_ins/$tool"
done
printf '#!%s\nprintf "%%s\\n" "BINARYEN_CORES=[${BINARYEN_CORES-unset}]" >> "%s"\nexport PATH="%s"\nexec "%s" "$@"\n' \
    "$shell" "$output_directory/given" "$PATH" "$real_opt" > "$stand_ins/wasm-opt"
printf '#!%s\necho "clang ran" >> "%s"\nexit 1\n' "$shell" "$output_directory/given" > "$stand_ins/clang"
chmod +x "$stand_ins/wasm-opt" "$stand_ins/clang"
env PATH="$stand_ins" BINARYEN_CORES=77 "$compiler" build "$output_directory/hello.ab" \
    --target wasm32-wasi -o "$output_directory/hello.wasm" --no-cache > "$output_directory/log" 2>&1 ||
    fail "a release WebAssembly build without \`env\` on PATH failed"
if grep -qF 'clang ran' "$output_directory/given"; then fail "a release WebAssembly build ran clang"; fi
grep -qxE 'BINARYEN_CORES=\[[1-9][0-9]?\]' "$output_directory/given" && ! grep -qF '[77]' "$output_directory/given" ||
    fail "wasm-opt got $(grep BINARYEN "$output_directory/given")"
echo "missing tool: wasm-opt gets its variable with no \`env\` on PATH, and clang is not run"

# The cache holds the object before the link, never the finished module: with the same cache, a build without wasm-opt does not leave its
# larger module for one that has it, nor the other way round.
mkdir "$output_directory/wasm-project"
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$output_directory/wasm-project/abla.toml"
cp "$output_directory/hello.ab" "$output_directory/wasm-project/main.ab"
cached_size() { # PATH ARGUMENTS...: the size of the release module built with that PATH and the shared cache
    local path=$1
    shift
    rm -f "$output_directory/cached.wasm"
    env PATH="$path" ABLA_CACHE_DIR="$output_directory/wasm-cache" "$compiler" build "$@" --target wasm32-wasi \
        -o "$output_directory/cached.wasm" > "$output_directory/log" 2>&1 || fail "a cached WebAssembly build failed"
    wc -c < "$output_directory/cached.wasm" | tr -d ' '
}
for source in "$output_directory/hello.ab" "--project $output_directory/wasm-project"; do
    rm -rf "$output_directory/wasm-cache"
    large=$(cached_size "$output_directory/wasm-path" $source)
    small=$(cached_size "$stand_ins" $source)
    again=$(cached_size "$output_directory/wasm-path" $source)
    ((small < large && again == large)) || fail "the cache kept a module: $large bytes without wasm-opt, $small with it, $again without"
    rm -rf "$output_directory/wasm-cache"
    [[ $(cached_size "$stand_ins" $source) == "$small" && $(cached_size "$output_directory/wasm-path" $source) == "$large" ]] ||
        fail "the cache kept the module of a build with wasm-opt"
done
echo "missing tool: a cached WebAssembly build follows the wasm-opt of its own PATH"
