#!/usr/bin/env bash
# Linux preflight for tools/test-libsystem-imports.sh. No SDK, system libraries
# or C objects are linked here. Only the Mac job sees linker and codegen additions,
# needed libraries and obsolete allowlist entries in the finished executables.
set -euo pipefail
export LC_ALL=C ABLA_DEBUG=0 ABLA_MACOS_SDK= ABLA_KEEP_LLVM_TEXT=1
unset ABLA_TEST_FAST_BUILDS
[[ $(uname -s) == Linux ]] || exit 0
compiler=${1:-build/ablac}
target=${2:-arm64-macos}
case "$target" in
    arm64-macos|x86_64-macos) ;;
    *) echo "expected arm64-macos or x86_64-macos" >&2; exit 2 ;;
esac
cd "$(dirname "${BASH_SOURCE[0]}")/.."
allow=tools/libsystem-imports-allowlist.txt
mkdir -p build
out=$(mktemp -d "$PWD/build/macos-ir.XXXXXX")
trap 'rm -rf "$out"' EXIT
fail() {
    echo "macOS imports ($target): $*" >&2
    tail -n 8 "$out/build.log" >&2
    exit 1
}

# A compiler build (it links LLVM) runs opt and llc even before checking for
# the SDK. Stop at opt's input, saving about a minute of codegen per target.
# Require our own stop and fresh target IR, never accept an arbitrary failure.
mkdir "$out/bin"
cat > "$out/bin/opt" <<'STOP'
#!/usr/bin/env bash
echo 'macOS import check reached opt' >&2
exit 80
STOP
chmod +x "$out/bin/opt"
status=0
ABLA_CODEGEN_INPROCESS=0 PATH="$out/bin:$PATH" "$compiler" build src/orc_main.ab \
    --target "$target" --no-cache -o "$out/compiler" >"$out/build.log" 2>&1 || status=$?
[[ $status == 80 ]] && grep -Fxq 'macOS import check reached opt' "$out/build.log" &&
    grep -Fq "target triple = \"${target%-macos}-apple-macosx" "$out/compiler.ll" ||
    fail "expected the compiler's $target IR before opt (exit $status)"

# Fold platform tests before removing dead code: unselected runtime branches
# also declare and call malloc, write, etc. llvm-nm uses the triple to mangle
# the surviving references (including address-taken functions) as Mach-O names.
opt -passes='function(simplifycfg,early-cse,simplifycfg),globaldce,strip-dead-prototypes' \
    "$out/compiler.ll" -o "$out/compiler.bc"
llvm-nm -uj "$out/compiler.bc" | sort -u > "$out/undefined"
# Inline assembly supplies e.g. _strlen. Bitcode nm shows both a definition
# and an undefined IR declaration. Subtract just definitions in this module.
llvm-nm --defined-only -j "$out/compiler.bc" | sort -u > "$out/defined"
# Only actual C API exports of our libLLVM are supplied by LLVM. A new
# reference cannot escape the check just by starting with LLVM.
llvm-nm -D --defined-only -j "$(llvm-config --link-shared --libfiles)" |
    sed 's/@.*//' | sed -n 's/^LLVM/_LLVM/p' | sort -u > "$out/llvm"
comm -23 "$out/undefined" "$out/defined" | comm -23 - "$out/llvm" > "$out/compiler.imports"
grep -Fxq '_main' "$out/defined" && [[ -s $out/compiler.imports ]] || fail 'missing compiler entry or imports'

# runtime/abla_darwin_compat.c defines exactly these two adapters for the
# calls below. Charge their libSystem imports to the caller. Never subtract
# symbols the adapter itself imports: Abla calling one directly must count.
record() {
    sed -e 's/^_malloc_trim$/_malloc_zone_pressure_relief/' \
        -e 's/^_abla_darwin_fork$/_fork/' -e "s/^/$1 /" >> "$out/actual"
}
record compiler < "$out/compiler.imports"

# Also cover the small --fast fixtures. Their actual Mach-O objects are cheap
# and ready before the missing SDK stops the build. Release LTO and the large
# TLS programs stay with tools/macos-libsystem-inventory.sh.
for name in files float-remainder hello strings-arrays tasks threads dylib-plain; do
    source=tests/cases/libc-imports/$name.ab
    flags=()
    if [[ $name == dylib-* ]]; then
        source=tests/cases/libsystem-dylibs/${name#dylib-}.ab
        flags+=(--emit shared-library)
    fi
    status=0
    "$compiler" build "$source" --fast --target "$target" --no-cache "${flags[@]}" \
        -o "$out/$name" >"$out/build.log" 2>&1 || status=$?
    [[ $status == 159 && -s $out/$name.o ]] && grep -Fq 'error[E_MACOS_SDK]' "$out/build.log" ||
        fail "$name: expected a Mach-O object and a missing SDK (exit $status)"
    llvm-nm -uj "$out/$name.o" | record "$name.fast"
done

sed '/^#/d; s/ ?$//' "$allow" | sort -u > "$out/allow"
sort -u "$out/actual" -o "$out/actual"
new=$(comm -13 "$out/allow" "$out/actual")
if [[ -n $new ]]; then
    printf 'macOS imports (%s): not in %s:\n%s\n' "$target" "$allow" "$new" >&2
    exit 1
fi
echo "macOS imports ($target): compiler IR and small fast programs within the allowlist"
