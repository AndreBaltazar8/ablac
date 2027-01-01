#!/usr/bin/env bash
# A collection that runs while regions are open and reads their blocks as roots (ABLA_GC_REGIONS=1, an internal switch, off by default):
# tests/cases/region-scan. What only a region holds stays (in fields, arrays, maps, closures, the region around the one that collects,
# several pages), and garbage of the ordinary heap goes meanwhile; without the switch nothing is collected then. With a second thread in
# one long region, the first one's garbage goes too. Plain, with freed memory overwritten (ABLA_GC_POISON=1) and with a collection at every
# safe point (ABLA_GC_STRESS=1); release and --fast. The same for AArch64 Linux where qemu-aarch64 is installed, release and with the switch on.
# A program without a region loads region-scan-idle.ab in place of region-scan.ab, and has none of its code.
# Usage: tools/test-region-scan.sh [<compiler>]
set -euo pipefail
export LC_ALL=C
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
case $(uname -s) in Linux|Darwin) ;; *) echo 'region scan: Linux and macOS only'; exit 0 ;; esac
out=build/region-scan
rm -rf "$out"
mkdir -p "$out"
fail() { echo "region scan: $1" >&2; exit 1; }
# `region` as a name opens none (bootstrapNativeGraphOpensRegions, src/toolchain.ab); `build` says in the compiler's trace which file it took.
printf 'import "abla/io"\n// region { in a comment }\nfun main: int { val region = "region {"; println(region); 0 }\n' > "$out/none.ab"
printf 'fun main: int { var size = 0; region { size = [1, 2].size }; size - 2 }\n' > "$out/one.ab"
for program in none one; do
    for mode in release fast; do
        flags=(--no-cache); [[ $mode == fast ]] && flags+=(--fast)
        ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" build "$out/$program.ab" -o "$out/$program-$mode" "${flags[@]}" > "$out/$program.trace" 2>&1 ||
            { tail -20 "$out/$program.trace" >&2; fail "$program did not build ($mode)"; }
        "$out/$program-$mode" > /dev/null || fail "$program failed ($mode)"
        idle=no
        if grep -F frontend.runtime.region-scan-idle "$out/$program.trace" > /dev/null; then idle=yes; fi
        [[ $idle == $([[ $program == none ]] && echo yes || echo no) ]] || fail "$program ($mode): idle region reading: $idle"
    done
    "$compiler" --emit-llvm "$out/$program.ab" > "$out/$program.ll"
done
if grep -F '__ablaRuntimeHostMarkRegionPage' "$out/none.ll" > /dev/null; then fail 'a program without regions has the code that reads them'; fi
grep -F '__ablaRuntimeHostMarkRegionPage' "$out/one.ll" > /dev/null || fail 'a program with a region has no code that reads it'
for mode in release fast; do
    flags=(); [[ $mode == fast ]] && flags=(--fast)
    for name in main threads storage; do
        "$compiler" build "tests/cases/region-scan/$name.ab" -o "$out/$name-$mode" --no-cache ${flags[@]+"${flags[@]}"} > "$out/$name.log" 2>&1 ||
            { cat "$out/$name.log" >&2; fail "$name did not build ($mode)"; }
    done
    for scan in 1 0; do
        collected=$([[ $scan == 1 ]] && echo true || echo false)
        for variant in ABLA_GC_X=0 ABLA_GC_POISON=1 ABLA_GC_STRESS=1; do
            for case in fields arrays strings closures outer large; do
                # A collection at every safe point, each of them reading 200,000 rows
                [[ $case == large && $variant == ABLA_GC_STRESS=1 ]] && continue
                status=0
                result=$(ulimit -c 0; env ABLA_GC_REGIONS=$scan "$variant" tools/run-limited.sh "$out/main-$mode" "$case" 2>&1) || status=$?
                [[ $status == 42 && $result == "$case wrong 0 collected $collected" ]] ||
                    fail "$case ($mode), regions $scan, $variant: status $status: ${result:0:400}"
            done
        done
    done
    # An array's storage from a run of small blocks, and from the heap's own ones.
    for runs in 1 0; do
        for variant in ABLA_GC_X=0 ABLA_GC_POISON=1; do
            status=0
            result=$(ulimit -c 0; env ABLA_GC_REGIONS=1 ABLA_GC_RUNS=$runs "$variant" tools/run-limited.sh "$out/storage-$mode" 2>&1) || status=$?
            [[ $status == 42 && $result == 'storage wrong 0' ]] || fail "storage ($mode), runs $runs, $variant: status $status: ${result:0:400}"
        done
    done
    # The other thread's texts come to about a gigabyte.
    for scan in 1 0; do
        status=0
        result=$(ulimit -c 0; ABLA_GC_REGIONS=$scan tools/run-limited.sh "$out/threads-$mode" 2>&1) || status=$?
        [[ $status == 42 && $result =~ ^collections\ ([0-9]+)\ live\ ([0-9]+)$ ]] || fail "threads ($mode), regions $scan: status $status: ${result:0:400}"
        if [[ $scan == 1 ]]; then
            ((BASH_REMATCH[1] >= 10 && BASH_REMATCH[2] < 100)) || fail "threads ($mode): $result with the collection of open regions"
        fi
    done
done
if [[ $(uname -sm) == 'Linux x86_64' ]] && command -v qemu-aarch64 > /dev/null; then
    for name in main threads storage; do
        "$compiler" build "tests/cases/region-scan/$name.ab" -o "$out/$name-arm" --target aarch64-linux --no-cache > "$out/$name.log" 2>&1 ||
            { cat "$out/$name.log" >&2; fail "$name did not build for AArch64"; }
    done
    for run in 'main fields' 'main arrays' 'main strings' 'main closures' 'main outer' 'main large' threads storage; do
        for variant in ABLA_GC_X=0 ABLA_GC_POISON=1; do
            read -r name case <<< "$run"
            status=0
            result=$(ulimit -c 0; env ABLA_GC_REGIONS=1 "$variant" tools/run-limited.sh qemu-aarch64 "$out/$name-arm" ${case:+"$case"} 2>&1) || status=$?
            [[ $status == 42 && ($name != main || $result == "$case wrong 0 collected true") ]] ||
                fail "$run (AArch64), $variant: status $status: ${result:0:400}"
        done
    done
fi
echo 'region scan: what only an open region holds survives a collection, and garbage goes while regions are open; without the switch no collection runs then'
