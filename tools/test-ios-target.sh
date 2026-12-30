#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root"
directory="$project_root/build/ios-target-test"
mkdir -p "$directory"

# Object generation uses LLVM's Apple backend, not an installed SDK. The
# archive/Simulator gate separately checks adapter compilation with real SDKs.
env -u ABLA_MACOS_SDK -u ABLA_APPLE_SDK_IPHONEOS \
    -u ABLA_APPLE_SDK_IPHONESIMULATOR \
    "$compiler" build tests/cases/ios-target/objects.ab \
    -o "$directory/driver" --fast --no-cache
"$project_root/tools/run-limited.sh" "$directory/driver"
for slice in device simulator; do
    llvm-objdump --macho --private-headers "$directory/$slice.o" \
        > "$directory/$slice.headers"
    llvm-nm "$directory/$slice.o" > "$directory/$slice.symbols"
    grep -q 'LC_BUILD_VERSION' "$directory/$slice.headers"
    grep -q ' _abla_ios_answer$' "$directory/$slice.symbols"
    llvm-nm --undefined-only "$directory/$slice.o" > "$directory/$slice.undefined"
    if grep -Eq '(^|[[:space:]])_?(LLVM|LLJIT)' "$directory/$slice.undefined"; then
        echo "iOS target: LLVM/JIT reference escaped into $slice object" >&2
        exit 1
    fi
done
grep -Eiq 'platform[[:space:]]+(IOS|2)[[:space:]]*$' "$directory/device.headers"
grep -Eiq 'platform[[:space:]]+(IOSSIMULATOR|7)[[:space:]]*$' "$directory/simulator.headers"
for fixture in unknown-sdk mismatched-sdk; do
    rm -f "$directory/$fixture"
    if "$compiler" build "tests/cases/ios-target/$fixture.ab" \
        -o "$directory/$fixture" --fast --no-cache \
        >"$directory/$fixture.log" 2>&1; then
        echo "iOS target: accepted $fixture" >&2
        exit 1
    fi
    code=E_BUILD_TARGET_SDK
    if [[ $fixture == mismatched-sdk ]]; then code=E_BUILD_TARGET_DEFINITION; fi
    grep -Fq "error[$code]" "$directory/$fixture.log"
    if [[ $fixture == unknown-sdk ]]; then [[ ! -e "$directory/$fixture" ]]; fi
done
# A refused call's place comes with the error itself, not only with the evaluation failure after it.
cat > "$directory/places.ab" <<'AB'
import "abla/build"
val target = #defineTarget("t", "apple-static", "macho", "arm64-apple-ios17.0", "", false, false)
val sdk = #defineTargetSdk("t", "iphoneos")
val input = #defineTargetLinkInput("t", "relative.so")
fun main(): int = 0
AB
if "$compiler" --emit-llvm "$directory/places.ab" >/dev/null 2>"$directory/places.log"; then
    echo 'iOS target: accepted places' >&2
    exit 1
fi
for place in E_BUILD_TARGET_DEFINITION:2:15 E_BUILD_TARGET_SDK:3:12 E_BUILD_TARGET_LINK_INPUT:4:14; do
    grep -F -A2 "error[${place%%:*}]" "$directory/places.log" | grep -Fx "  --> $directory/places.ab:${place#*:}" > /dev/null ||
        { echo "iOS target: ${place%%:*} is not placed at ${place#*:}" >&2; cat "$directory/places.log" >&2; exit 1; }
done
# The same call as a top-level action, which is evaluated elsewhere.
printf '%s\n' 'import "abla/build"' '#defineTarget("t", "apple-static", "macho", "arm64-apple-ios17.0", "", false, false)' 'fun main(): int = 0' > "$directory/action.ab"
if "$compiler" --emit-llvm "$directory/action.ab" >/dev/null 2>"$directory/action.log"; then
    echo 'iOS target: accepted action' >&2
    exit 1
fi
grep -F -A2 'error[E_BUILD_TARGET_DEFINITION]' "$directory/action.log" | grep -Fx "  --> $directory/action.ab:2:2" > /dev/null ||
    { echo 'iOS target: the action has no place' >&2; cat "$directory/action.log" >&2; exit 1; }
# Two refusals come only once the build's targets are put together, after the call returned.
for case in 'unsupported object format|"t", "arm64-apple-ios17.0", "macho", "gnu"' "duplicate target|\"x86_64-linux\", \"x86_64-unknown-linux-gnu\", \"elf\", \"none\""; do
    printf '%s\n' 'import "abla/build"' "#defineTarget(${case#*|}, \"none\", false, false)" 'fun main(): int = 0' > "$directory/late.ab"
    if "$compiler" build "$directory/late.ab" -o "$directory/late" --no-cache >"$directory/late.log" 2>&1; then
        echo "iOS target: accepted ${case%%|*}" >&2
        exit 1
    fi
    grep -F -A2 "${case%%|*}" "$directory/late.log" | grep -Fx "  --> $directory/late.ab:2:2" > /dev/null ||
        { echo "iOS target: ${case%%|*} has no place" >&2; cat "$directory/late.log" >&2; exit 1; }
done
echo 'iOS target: SDK-free device/simulator objects and SDK refusals passed'
