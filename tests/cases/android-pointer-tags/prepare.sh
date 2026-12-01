#!/usr/bin/env bash
# Generates source-synchronized private RSA tests and a tagged A64 libc shim.
#
# All guest loads/stores really carry their tags under qemu-aarch64 TBI. The allocator never
# strips returned pointers. free/realloc reject a changed tag. This tests TBI, not MTE,
# bionic, real TLS interoperability or an Android device.
# Usage: prepare.sh ROOT SYSROOT OUTPUT
set -euo pipefail
# setup_failed labels these, with status 2; its fixed text prints no case line (a path in it is printed as given): SYSROOT
# not a directory; its bignum/core.ab not a file; either RSA marker not exactly one whole line; its host.ab not a file;
# main.ab without exactly one line holding "@HOST_PLATFORM@", the double quotes included; OUTPUT not under ROOT; the
# generated start file, tagged-base.s, without exactly one whole line calling simd_checks. Errors from other commands
# (mkdir, cp, cat, awk, grep, sed, rm, tagged.awk's own), a missing argument and a bad ROOT are not labelled; nor is a
# build driver's input, release-build.ab.in or fast-build.ab.in beside this script, that cat can't read. If setup_failed
# can't write its message, the script ends with status 1.
setup_failed() { echo "tagged pointers: setup failed: $1" >&2; exit 2; }
root=$(cd "$1" && pwd)
[[ -d $2 ]] || setup_failed "no library root at $2"
sysroot=$(cd "$2" && pwd)
mkdir -p "$3"
out=$(cd "$3" && pwd)
here=$root/tests/cases/android-pointer-tags
printf 'compileCapabilities = ["filesystem.write"]\n' > "$out/abla.toml"
# The raw bignum engine of the sysroot's library (a file of its own that no program can import by name) as a module beside the fixture.
[[ -f $sysroot/stdlib/abla/crypto/bignum/core.ab ]] || setup_failed "no $sysroot/stdlib/abla/crypto/bignum/core.ab"
cp "$sysroot/stdlib/abla/crypto/bignum/core.ab" "$out/bignum-core.ab"

# The RSA secret bignum primitives of the sysroot's library, between their markers.
source=$sysroot/stdlib/abla/crypto/rsa/entry.ab
begin='// BEGIN RSA SECRET BIGNUM PRIMITIVES'
end='// END RSA SECRET BIGNUM PRIMITIVES'
[[ $(grep -cxF "$begin" "$source") == 1 && $(grep -cxF "$end" "$source") == 1 ]] ||
    setup_failed "each RSA primitive marker must be exactly one line of $source"
host=$sysroot/stdlib/abla/runtime/platform/host.ab
[[ -f $host ]] || setup_failed "no $host"
[[ $(grep -cF '"@HOST_PLATFORM@"' "$here/main.ab") == 1 ]] ||
    setup_failed 'main.ab must hold "@HOST_PLATFORM@", quotes included, on exactly one line'
# The platform path as a string literal (backslash and quote escaped).
escaped=${host//\\/\\\\}
escaped=${escaped//\"/\\\"}
{
    awk -v path="\"$escaped\"" '{ i = index($0, "\"@HOST_PLATFORM@\""); if (i) $0 = substr($0, 1, i - 1) path substr($0, i + 17); print }' "$here/main.ab"
    printf '\n'
    awk -v b="$begin" -v e="$end" '$0 == b { on = 1 } on { print } $0 == e { on = 0 }' "$source"
} > "$out/fixture.ab"

# Relative to the repository root, as the driver names them.
relative=${out#"$root"/}
[[ $relative != "$out" ]] || setup_failed "$out is not under $root"
for profile in release fast; do
    cat "$here/$profile-build.ab.in" > "$out/$profile-build.ab"
done

awk -v fragments="$here" -f "$here/tagged.awk" "$root/tests/cases/simd/aarch64-start.s" > "$out/tagged-base.s"
for entry in values pages descriptor rsa bad_free bad_realloc; do
    [[ $(grep -cx '    bl simd_checks' "$out/tagged-base.s") == 1 ]] ||
        setup_failed 'the generated start file must call simd_checks on exactly one line'
    sed "s/^    bl simd_checks\$/    bl tagged_$entry/" "$out/tagged-base.s" > "$out/$entry-start.s"
done
rm -f "$out/tagged-base.s"
echo 'tagged pointer fixture: real RSA helpers + A64 tagged allocator generated'
