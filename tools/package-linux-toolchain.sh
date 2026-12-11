#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
    printf 'usage: %s <ablac> <abla-root> <output.tar.gz>\n' "$0" >&2
    exit 2
fi

compiler_binary=$(realpath "$1")
abla_root=$(realpath "$2")
output=$(realpath -m "$3")

[[ -x $compiler_binary ]] || {
    printf 'missing compiler executable: %s\n' "$compiler_binary" >&2
    exit 1
}
for directory in "$abla_root/runtime" "$abla_root/stdlib"; do
    [[ -d $directory ]] || {
        printf 'missing Abla sysroot directory: %s\n' "$directory" >&2
        exit 1
    }
done
tools_to_copy=(clang ld.lld llc lld llvm-ar llvm-as llvm-config llvm-extract llvm-readelf llvm-split opt wasm-ld wasm-opt)
if [[ -n ${ABLA_PORTABLE_LLVM_ROOT:-} ]]; then
    tools_to_copy+=(llvm-dwarfdump)
fi
for tool in "${tools_to_copy[@]}" patchelf; do
    command -v "$tool" >/dev/null 2>&1 || {
        printf 'missing packaging tool: %s\n' "$tool" >&2
        exit 1
    }
done

working=$(mktemp -d)
cleanup() {
    local status=$?
    trap - EXIT
    if ! chmod -R u+w -- "$working" || ! rm -rf -- "$working"; then
        printf 'failed to clean temporary packaging directory: %s\n' "$working" >&2
        if [[ $status -eq 0 ]]; then status=1; fi
    fi
    return "$status"
}
trap cleanup EXIT
bundle="$working/abla-toolchain-x86_64-linux"
mkdir -p "$bundle/bin" "$bundle/lib" "$bundle/libexec" \
    "$bundle/share/abla" "$bundle/share/licenses"

cp "$compiler_binary" "$bundle/libexec/ablac.bin"
for tool in "${tools_to_copy[@]}"; do
    cp "$(realpath "$(command -v "$tool")")" "$bundle/libexec/$tool"
    ln -s "../libexec/$tool" "$bundle/bin/$tool"
done
# Admit the plugin against the original portable cohort before any ELF edits.
plan_source=${ABLA_PORTABLE_LLVM_ROOT:+$ABLA_PORTABLE_LLVM_ROOT/bin}
if [[ -n $plan_source && ( -e $plan_source/abla-release-plan.so || -e $plan_source/abla-release-plan.so.llvm ) ]]; then
    "$abla_root/tools/abla-release-plan-driver" check \
        "$(realpath "$(command -v opt)")" "$plan_source/abla-release-plan.so"
    cp "$plan_source/abla-release-plan.so" "$bundle/bin/"
    cp "$abla_root/tools/abla-release-plan-driver" "$bundle/bin/"
else
    echo 'release planner: skipped (the pinned portable LLVM has no companion)'
fi
cp -R "$abla_root/runtime" "$abla_root/stdlib" "$bundle/share/abla/"
cp "$abla_root/LICENSE" "$bundle/share/licenses/abla.txt"
if [[ -n ${ABLA_PORTABLE_LLVM_ROOT:-} ]]; then
    cp "$ABLA_PORTABLE_LLVM_ROOT/LICENSE.TXT" "$bundle/share/licenses/llvm.txt"
    cp "$ABLA_PORTABLE_LLVM_ROOT/SOURCE" "$bundle/share/llvm-source.txt"
fi
chmod 0755 "$bundle/libexec/ablac.bin" "$bundle"/libexec/*

cat > "$bundle/bin/ablac" <<'SH'
#!/bin/sh
set -eu
# Resolve links to the launcher (a bin directory elsewhere may link to it), so
# the root and its sysroot are the toolchain's own.
launcher=$0
while [ -L "$launcher" ]; do
    target=$(readlink "$launcher")
    case $target in
        /*) launcher=$target ;;
        *) launcher=$(dirname -- "$launcher")/$target ;;
    esac
done
root=$(CDPATH= cd -- "$(dirname -- "$launcher")/.." && pwd)
# Deeply nested programs (large JSON literals, typed source graphs) need more
# than the default stack: take up to 128 MiB, within the hard limit, as the
# repository launcher does. ABLA_MAX_STACK_KB chooses another size.
stack_kb=${ABLA_MAX_STACK_KB:-131072}
hard_stack_kb=$(ulimit -H -s)
case $hard_stack_kb in
    ''|*[!0-9]*) ;;
    *) if [ "$hard_stack_kb" -lt "$stack_kb" ]; then stack_kb=$hard_stack_kb; fi ;;
esac
ulimit -S -s "$stack_kb" 2>/dev/null || :
export ABLA_SYSROOT="$root/share/abla"
export PATH="$root/bin:$PATH"
exec "$root/libexec/ablac.bin" "$@"
SH
chmod 0755 "$bundle/bin/ablac"

copy_dependencies() {
    local executable=$1
    local dependency
    local destination
    while IFS= read -r dependency; do
        case $(basename "$dependency") in
            ld-linux-*.so.*|libc.so.*|libm.so.*|libpthread.so.*|libdl.so.*|librt.so.*)
                continue
                ;;
        esac
        destination="$bundle/lib/$(basename "$dependency")"
        if [[ ! -e $destination ]]; then
            cp -L "$dependency" "$destination"
            chmod u+w "$destination"
        fi
    done < <(ldd "$executable" | awk '/=> \/[^ ]+/ { print $3 }')
}

for executable in "$bundle/libexec/ablac.bin" "$bundle"/libexec/*; do
    copy_dependencies "$executable"
done

# Once the cohort is in the package, its loader must find only the bundled
# files and the container's system library. Never mask a missing packaged LLVM.
if [[ -n ${ABLA_PORTABLE_LLVM_ROOT:-} ]]; then unset LD_LIBRARY_PATH; fi

for executable in "$bundle/libexec/ablac.bin" "$bundle"/libexec/*; do
    if patchelf --print-interpreter "$executable" >/dev/null 2>&1; then
        # $ORIGIN is interpreted by the dynamic loader, not this shell.
        patchelf --set-interpreter /lib64/ld-linux-x86-64.so.2 "$executable"
        # shellcheck disable=SC2016
        patchelf --set-rpath '$ORIGIN/../lib' "$executable"
    fi
done
for library in "$bundle"/lib/*.so*; do
    # shellcheck disable=SC2016
    patchelf --set-rpath '$ORIGIN' "$library"
done

if [[ -f $bundle/bin/abla-release-plan.so ]]; then
    # Packaging rewrites the interpreter and RPATH. Attest the final binaries.
    "$bundle/bin/abla-release-plan-driver" bind "$bundle/bin/opt" "$bundle/bin/abla-release-plan.so" \
        > "$bundle/bin/abla-release-plan.so.llvm"
fi

# clang's resource directory, beside its executable's ../lib: its compiler-rt builtins are
# the only runtime a program that brings no C library links (#806), so a machine without C
# development files (no libgcc) builds it.
resource_dir=$(clang -print-resource-dir)
resource_version=$(basename "$resource_dir")
mkdir -p "$bundle/lib/clang"
cp -R "$resource_dir" "$bundle/lib/clang/$resource_version"
builtins=$(clang --rtlib=compiler-rt -print-libgcc-file-name)
[[ -f $builtins ]] || {
    printf 'missing compiler-rt builtins (libclang-rt-23-dev): %s\n' "$builtins" >&2
    exit 1
}
[[ -f $bundle/lib/clang/$resource_version/${builtins#"$resource_dir"/} ]] || {
    printf 'the packaged resource directory lacks %s\n' "${builtins#"$resource_dir"/}" >&2
    exit 1
}

# Build the native installer with the packaged compiler only now: before the
# loops above, libexec/ablac.bin still names the build host's loader and cannot
# start here. Then give the installer the same loader and bundled libraries.
mkdir -p "$working/native-build"
"$bundle/bin/ablac" build "$abla_root/tools/xtensa-native/main.ab" --no-cache \
    -o "$working/native-build/installer"
installer="$bundle/libexec/abla-install-xtensa-native"
cp "$working/native-build/installer" "$installer"
chmod 0755 "$installer"
copy_dependencies "$installer"
if patchelf --print-interpreter "$installer" >/dev/null 2>&1; then
    patchelf --set-interpreter /lib64/ld-linux-x86-64.so.2 "$installer"
    # shellcheck disable=SC2016
    patchelf --set-rpath '$ORIGIN/../lib' "$installer"
fi
for library in "$bundle"/lib/*.so*; do
    # shellcheck disable=SC2016
    patchelf --set-rpath '$ORIGIN' "$library"
done

for package in clang-23 libbsd0 libclang-rt-23-dev libedit2 libffi8 libgcc-s1 \
    libicu70 libllvm23 liblzma5 libmd0 libstdc++6 libtinfo6 \
    libxml2 libzstd1 zlib1g; do
    copyright="/usr/share/doc/$package/copyright"
    if [[ -r $copyright ]]; then
        cp "$copyright" "$bundle/share/licenses/$package.txt"
    fi
done

# wasm-opt is the repo's nix pin's static Binaryen (Apache-2.0), not a distribution package: it has no copyright file here, so the
# license text of the container's base files stands for it.
if [[ -r /usr/share/common-licenses/Apache-2.0 ]]; then
    {
        printf 'Binaryen (wasm-opt), from the nixpkgs pinned in nix/nixpkgs.nix, under the Apache License 2.0:\n\n'
        cat /usr/share/common-licenses/Apache-2.0
    } > "$bundle/share/licenses/binaryen.txt"
fi

# Add the optional installer after the executable/dependency loops above.
"$(dirname -- "${BASH_SOURCE[0]}")/package-xtensa-installer.sh" "$bundle"
ln -s ../libexec/abla-install-xtensa-native "$bundle/bin/abla-install-xtensa"

"$bundle/bin/ablac" --seed-stdlib-discovery
# The prebuilt runtime of --fast builds (src/toolchain.ab, bootstrapFastRuntimeShip), with debug information (the default) and
# without, built by the packaged compiler as installed (after its patchelf above: the key names the compiler's image).
printf 'import "abla/io"\nfun main: int { println("hello"); 0 }\n' > "$working/native-build/fast-seed.ab"
for debug in --debug --no-debug; do
    ABLA_CACHE_DIR="$working/fast-runtime-cache" ABLA_SEED_FAST_RUNTIME=1 \
        "$bundle/bin/ablac" build "$working/native-build/fast-seed.ab" --fast "$debug" --no-cache -o "$working/native-build/fast-seed"
done
shipped_runtimes=("$bundle"/share/abla/fast-runtime-v1/*/record)
[[ ${#shipped_runtimes[@]} == 2 && -s ${shipped_runtimes[0]} && -s ${shipped_runtimes[1]} ]]

mkdir -p "$(dirname "$output")"
tar -C "$working" -czf "$output" abla-toolchain-x86_64-linux
(
    cd "$(dirname "$output")"
    sha256sum "$(basename "$output")" > "$(basename "$output").sha256"
)
