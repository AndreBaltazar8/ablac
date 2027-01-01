#!/usr/bin/env bash
# A raw block that becomes a string (adoptNativeString) is garbage a collection must get to (tests/cases/adopted-text). A loop that makes nothing
# else had no safe point and kept every string: each library call that returns one runs in such a loop here, in 100 MB of address space, where the
# strings are 290 MB and more. Then the safe point itself, at the adoption's entry: with a collection at every one, four threads' blocks and
# strings promoted out of regions (also on Wasm) keep their bytes, and do not once the pin is taken out of a copy of the library (on Wasm, the
# rule that no collection runs in a region). On the host the pin alone keeps promoted strings, without that rule, also when a collection reads
# the open regions (ABLA_GC_REGIONS=1).
# (repeats.ab, export.ab, live.ab: the other ways an adoption repeats.)
# Usage: tools/test-adopted-text.sh [compiler]
set -euo pipefail
# Half of these runs are release builds, also where a suite asks for development ones.
unset ABLA_TEST_FAST_BUILDS
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
[[ $(uname -s) == Linux ]] || { echo 'adopted text: Linux only'; exit 0; }
out="$root/build/adopted-text"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "adopted text: $1" >&2; exit 1; }
build() { # name output [flags...]
    local name=$1 output=$2
    shift 2
    "$compiler" build "tests/cases/adopted-text/$name.ab" -o "$output" --no-cache "$@" > "$output.log" 2>&1 || { cat "$output.log" >&2; fail "$name did not build"; }
}
# name:rounds:the bytes in all
for case in descriptor:100000:409600000 websocket:100000:409600000 compact:100000:409600000 compact-copied:100000:409600000 \
    cstring:100000:409600000 poll:4000000:48000000; do
    IFS=: read -r name rounds total <<< "$case"
    for mode in --fast ""; do
        build "$name" "$out/$name" ${mode:+"$mode"}
        status=0
        result=$( (ulimit -v 100000; exec timeout 60 "$out/$name" "$rounds") 2>&1) || status=$?
        [[ $status -eq 0 && $result == "$total" ]] || fail "$name (${mode:-release}): status $status after $rounds rounds in 100 MB: $(head -c 200 <<< "$result")"
    done
done
# Other ways to repeat an adoption: a loop two calls away, recursion, mutual recursion, a closure, a generator
# and a callback C calls. The recursions keep 4,000 frames, so their rounds are 64 KB.
for mode in --fast ""; do
    build repeats "$out/repeats" ${mode:+"$mode"}
    for shape in calls:100000:409600000 closure:100000:409600000 generator:100000:409600000 callback:100000:409600000 \
        recursion:4000:262144000 mutual:4000:262144000; do
        IFS=: read -r name rounds total <<< "$shape"
        status=0
        result=$( (ulimit -v 100000; exec timeout 60 "$out/repeats" "$name" "$rounds") 2>&1) || status=$?
        [[ $status -eq 0 && $result == "$total" ]] || fail "repeats $name (${mode:-release}): status $status after $rounds rounds in 100 MB: $(head -c 200 <<< "$result")"
    done
done
# An export JavaScript calls 100,000 times, 6.5 GB in all.
build build "$out/export-driver"
"$out/export-driver" || fail 'the export module did not build'
[[ $(node tests/cases/adopted-text/export.mjs "$out/export.wasm" 2>&1) == '6553600000 true' ]] || fail 'an export called again and again keeps its strings'
# A loop that goes on across a reload: only then does the function it calls adopt anything, 2.6 GB in all.
# (The launcher sets a limit of its own, which must fit in this one, here and below.)
cp tests/cases/adopted-text/live.ab "$out/live.ab"
result=$( (ulimit -v 2500000; export ABLA_MAX_MEMORY_MB=2400; exec timeout 120 "$compiler" run --live "$out/live.ab" -- "$out/live.ab") 2>&1) || true
[[ $result == *2621440010 ]] || fail "a loop across a reload: $(tail -c 300 <<< "$result")"
# The same at compile time, in the compiler's own process (compiled evaluation: the interpreter does not cross the bridge).
(ulimit -v 3000000; export ABLA_MAX_MEMORY_MB=2900; ABLA_COMPILE_EVAL=jit build bridge "$out/bridge") || fail 'compile-time strings do not stay in 3 GB'
[[ $("$out/bridge") == 4096000000 ]] || fail 'the compile-time loop has the wrong total'
held() { # expected-line program [regions]: runs it with a collection at every safe point (ABLA_GC_REGIONS: 0 or 1)
    local status=0 result
    result=$(ABLA_GC_REGIONS=${3:-0} ABLA_GC_STRESS=1 ABLA_GC_POISON=1 timeout 120 "$2" 2>&1) || status=$?
    [[ $status -eq 0 && $result == "$1" ]]
}
for mode in --fast ""; do
    build stress "$out/stress" ${mode:+"$mode"}
    held 'adopted text: every byte held' "$out/stress" || fail "a block lost its bytes at the safe point before it became a string (${mode:-release})"
done
for mode in --fast ""; do
    build region "$out/region" ${mode:+"$mode"}
    for regions in 0 1; do
        held 'promoted text: every byte held' "$out/region" $regions || fail "a promoted string lost its bytes (${mode:-release}, regions $regions)"
    done
done
build region "$out/region.wasm" --target wasm32-wasi
[[ $(timeout 120 wasmtime "$out/region.wasm" 2>&1) == 'promoted text: every byte held' ]] || fail 'a promoted string lost its bytes on Wasm'
# The controls: the same programs over a library without the protection must fail.
changed() { # name file lines sed-expression
    mkdir "$out/$1"
    cp -R stdlib "$out/$1/"
    sed "$4" "stdlib/abla/$2" > "$out/$1/stdlib/abla/$2"
    [[ $(diff "stdlib/abla/$2" "$out/$1/stdlib/abla/$2" | grep -c '^<') -eq $3 ]] || fail "$1: $2 no longer has the $3 lines that protect it"
}
changed unpinned unsafe/memory/entry.ab 1 's/__ablaRuntimeAllocateLayout(size, 10)/__ablaRuntimeAllocateLayout(size, 1)/'
ABLA_STDLIB="$out/unpinned/stdlib" build stress "$out/stress-unpinned"
! held 'adopted text: every byte held' "$out/stress-unpinned" || fail 'the stress program does not notice blocks that are not pinned'
# A promoted string's block is pinned until it is adopted: it stays whole even where a collection runs in a region, and only then does the
# program notice a block that is not. Without ABLA_GC_REGIONS=1 no collection runs there: that rule goes too, in the collection and at the
# safe point.
promoted='s/val promoted = __ablaRuntimePlatformAllocateLayout(size, 10)/val promoted = __ablaRuntimePlatformAllocate(size)/'
bars='s/RegionScans(): bool = __ablaRuntimeHostRegionScan$/RegionScans(): bool = true/; s/^ *if (!__ablaRuntimeHostRegionScan) return false$//'
changed region-host runtime/platform/region-scan.ab 2 "$bars"
ABLA_STDLIB="$out/region-host/stdlib" build region "$out/region-collecting"
held 'promoted text: every byte held' "$out/region-collecting" || fail 'a promoted string lost its bytes to a collection in a region'
changed region-host-unpinned runtime/platform/host.ab 1 "$promoted"
cp "$out/region-host/stdlib/abla/runtime/platform/region-scan.ab" "$out/region-host-unpinned/stdlib/abla/runtime/platform/"
ABLA_STDLIB="$out/region-host-unpinned/stdlib" build region "$out/region-collecting"
! held 'promoted text: every byte held' "$out/region-collecting" || fail 'the region program does not notice a promoted block that is not pinned'
changed region-unpinned runtime/platform/host.ab 1 "$promoted"
ABLA_STDLIB="$out/region-unpinned/stdlib" build region "$out/region-unpinned.out"
! held 'promoted text: every byte held' "$out/region-unpinned.out" 1 ||
    fail 'the region program does not notice a promoted block that is not pinned when collections read regions'
changed region-wasm runtime/platform/wasm.ab 2 's/__ablaRuntimeWasmRegion != 0 || __ablaRuntimeWasmRegionsSuspended != 0/false/'
ABLA_STDLIB="$out/region-wasm/stdlib" build region "$out/region-collecting.wasm" --target wasm32-wasi
[[ $(timeout 120 wasmtime "$out/region-collecting.wasm" 2>&1) != 'promoted text: every byte held' ]] || fail 'the region program does not notice a collection in a region on Wasm'
echo 'adopted text: loops of adopted strings stay in 100 MB however they repeat, and blocks and promoted strings keep their bytes at every safe point'
