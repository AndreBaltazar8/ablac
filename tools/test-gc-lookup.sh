#!/usr/bin/env bash
# How a collection finds the allocation a pointer names: from the registry alone when the pointer is
# a payload's start (reading only inside the ranges /proc/self/maps lists), through the page directory
# otherwise. ABLA_GC_LOOKUP forces each fallback (directory: never from the registry; nomaps: as if
# /proc/self/maps were unreadable; untagged: as if the heap's addresses were not in the mapped ranges,
# which is what tagged pointers look like), and ABLA_GC_STRESS=1 checks the registry's answer against the
# directory's at every pointer. The result is the same in every mode; memoryHeapStat 5 and 6 say which
# way the collections went.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/gc-lookup"
mkdir -p "$out"
fail() {
    echo "gc lookup: $1" >&2
    exit 1
}
"$compiler" build "$project_root/tests/cases/gc-lookup/main.ab" -o "$out/exact" --fast --no-cache
"$compiler" build "$project_root/tests/cases/gc-lookup/interior.ab" -o "$out/interior" --fast --no-cache

result='total 72045600000 kept 1999000'
default=$("$out/exact")
[[ $default == "$result"$'\n'"lazy true directory false" ]] || fail "default: '$default'"
if [[ -r /proc/self/maps ]]; then
    for mode in directory nomaps untagged; do
        forced=$(ABLA_GC_LOOKUP=$mode "$out/exact")
        [[ $forced == "$result"$'\n'"lazy false directory true" ]] || fail "ABLA_GC_LOOKUP=$mode: '$forced'"
    done
fi
stressed=$(ABLA_GC_STRESS=1 ABLA_GC_GROWTH=2097152 "$out/exact")
[[ $stressed == "$result"$'\n'"lazy false directory true" ]] || fail "under ABLA_GC_STRESS=1: '$stressed'"

# A setting is found wherever it stands among the others, and a name that only starts like one is not it.
forced=$(env -i ABLA_=1 ABLA=2 ABLA_GC_LOOKU=nomaps OTHER=3 ABLA_GC_LOOKUP=directory ABLA_GC_LOOKUP_=nomaps "$out/exact")
[[ $forced == "$result"$'\n'"lazy false directory true" ]] || fail "ABLA_GC_LOOKUP among others: '$forced'"
forced=$(env -i ABLA=2 ABLA_GC_LOOKUP_=directory OTHER=3 "$out/exact")
[[ $forced == "$default" ]] || fail "a name that only starts like ABLA_GC_LOOKUP: '$forced'"

# C code may change the environment before a late lookup (unsetenv closes the gap in the array): the answers stay those of a look
# through all of it.
sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
    "$project_root/tests/cases/gc-lookup/settings.ab" > "$out/settings.ab"
"$compiler" build "$out/settings.ab" -o "$out/settings" --fast --no-cache --stdlib-internals
if [[ $(uname -sm) == 'Linux x86_64' ]]; then
    settings=$(env -i OTHER_1=1 X=2 Y=3 ABLA_TEST_A=a Z=4 ABLA_TEST_B=b LAST=5 "$out/settings") ||
        fail "settings in a changing environment: exit $?, '$settings'"
    [[ $settings == 'settings of 7 variables wrong 0' ]] || fail "settings in a changing environment: '$settings'"
    settings=$(env -i "$out/settings") || fail "settings in an empty environment: exit $?, '$settings'"
fi

# A kept slice points into its parent's block: the directory is needed, the result the same.
interior=$("$out/interior")
expected_interior='total 3948890 kept 66000 first 0-with-some-longer-text-to-slice- last 1999-with-some-longer-text-to-sli'
expected_interior+=$'\nlarge 299998 bca cab'
[[ $interior == "$expected_interior"$'\n'"directory true" ]] || fail "interior pointers: '$interior'"
forced=$(ABLA_GC_LOOKUP=directory "$out/interior")
[[ $forced == "$expected_interior"$'\n'"directory true" ]] || fail "interior pointers, ABLA_GC_LOOKUP=directory: '$forced'"

# The large block found last answers for its slices only until the next collection: a dropped text's memory is
# reused by small ones. Keeping the answer across collections loses some of them.
"$compiler" build "$project_root/tests/cases/gc-lookup/reuse.ab" -o "$out/reuse" --no-cache
for workers in 1 4; do
    reused=$(ABLA_GC_WORKERS=$workers "$out/reuse") || fail "reused memory, $workers workers: exit $?, '$reused'"
    [[ $reused == 'reuse 240160' ]] || fail "reused memory, $workers workers: '$reused'"
done

# The system calls themselves failing (a null path; a bad descriptor): the directory, the same result.
if [[ -r /proc/self/maps ]]; then
    for mode in openfail readfail; do
        forced=$(ABLA_GC_LOOKUP=$mode "$out/exact")
        [[ $forced == "$result"$'\n'"lazy false directory true" ]] || fail "ABLA_GC_LOOKUP=$mode: '$forced'"
    done
    "$compiler" build "$project_root/tests/cases/gc-lookup/mappings.ab" -o "$out/mappings" --fast --no-cache
    # Mappings: a few (lazy), about 2,200 (the listing outgrows 128 KiB, so its buffer is a mapping of its own;
    # still lazy), about 4,000 (over 256 KiB: the directory). The program's own answer is the same each way.
    # (Captured whole and cut in the shell: `| head -1` closes the pipe early, and the program then dies of
    # SIGPIPE, which pipefail turns into exit 141 whenever it is slow to write its second line.)
    base=$("$out/mappings" 0)
    base=${base%%$'\n'*}
    for pages in 64 4400; do
        answer=$("$out/mappings" "$pages")
        [[ $answer == "$base"$'\n'"lazy true directory false" ]] || fail "$pages pages: '$answer'"
    done
    answer=$("$out/mappings" 9000)
    [[ $answer == "$base"$'\n'"lazy false directory true" ]] || fail "9000 pages: '$answer'"
fi

# Garbage as candidates (0, -1, 2^63, the bytes around each mapped range, a PROT_NONE page, a page that is
# gone, the snapshot's own buffer): none is an allocation, none faults the lookup.
if [[ -r /proc/self/maps ]]; then
    sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
        "$project_root/tests/cases/gc-lookup/garbage.ab" > "$out/garbage.ab"
    "$compiler" build "$out/garbage.ab" -o "$out/garbage" --fast --no-cache --stdlib-internals
    garbage=$("$out/garbage") || fail "garbage candidates: '$garbage'"
    [[ $garbage == 'garbage candidates taken for allocations: 0' ]] || fail "garbage candidates: '$garbage'"
fi
# What the marker does with a block that holds no references, and with one that does.
sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
    "$project_root/tests/cases/gc-lookup/leaf.ab" > "$out/leaf.ab"
"$compiler" build "$out/leaf.ab" -o "$out/leaf" --fast --no-cache --stdlib-internals
leaf=$("$out/leaf") || fail "blocks without references: exit $?, '$leaf'"
[[ $leaf == 'leaf blocks: 0 '* ]] || fail "blocks without references: '$leaf'"
# What a mark counts as kept is what the sweep keeps, with one marking thread or four, and with a region open.
sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
    "$project_root/tests/cases/gc-lookup/counted.ab" > "$out/counted.ab"
"$compiler" build "$out/counted.ab" -o "$out/counted" --fast --no-cache --stdlib-internals
for setting in ABLA_GC_POISON=0 ABLA_GC_POISON=1 ABLA_GC_STRESS=1 ABLA_GC_LOOKUP=directory; do
    for regions in 0 1; do
        serial=$(env "$setting" ABLA_GC_REGIONS=$regions ABLA_GC_WORKERS=0 "$out/counted") ||
            fail "counted blocks, $setting, regions $regions: exit $?, '$serial'"
        [[ $serial == *'counted 0 '* ]] || fail "counted blocks, $setting, regions $regions: '$serial'"
        [[ $regions == 0 || $serial == *'region collected 1 '* ]] || fail "no collection in the region, $setting: '$serial'"
        parallel=$(env "$setting" ABLA_GC_REGIONS=$regions ABLA_GC_WORKERS=4 "$out/counted") ||
            fail "counted blocks, $setting, regions $regions, 4 threads: exit $?, '$parallel'"
        [[ $parallel == "$serial" ]] || fail "counted blocks, $setting, regions $regions: 4 threads '$parallel', one '$serial'"
    done
done
# A hosted Windows program has no /proc: its collections take the same lookup from VirtualQuery's ranges (the runtime's
# call 4011), under Wine here and on the Windows runner (tests/cases/windows/programs.txt). Forcing the walk to fail
# (openfail), or no ranges (nomaps), or stress, takes the directory.
if command -v lld-link > /dev/null; then
    "$compiler" build "$project_root/tests/cases/gc-lookup/main.ab" -o "$out/exact.exe" --target x86_64-windows-hosted --fast --no-cache
    # Wine's own messages (D-Bus warnings among them) go to wine.err, out of the output compared.
    : > "$out/wine.err"
    status=0
    windows=$("$project_root/tools/windows/wine-run.sh" "$out/exact.exe" 2>>"$out/wine.err" | tr -d '\r') || status=$?
    if [[ $status != 125 ]]; then
        [[ $status == 0 && $windows == "$result"$'\n'"lazy true directory false" ]] || fail "Windows, default: status $status, '$windows'"
        for mode in openfail nomaps; do
            forced=$(ABLA_GC_LOOKUP=$mode "$project_root/tools/windows/wine-run.sh" "$out/exact.exe" 2>>"$out/wine.err" | tr -d '\r')
            [[ $forced == "$result"$'\n'"lazy false directory true" ]] || fail "Windows, ABLA_GC_LOOKUP=$mode: '$forced'"
        done
        stressed=$(ABLA_GC_STRESS=1 ABLA_GC_GROWTH=2097152 "$project_root/tools/windows/wine-run.sh" "$out/exact.exe" 2>>"$out/wine.err" | tr -d '\r')
        [[ $stressed == "$result"$'\n'"lazy false directory true" ]] || fail "Windows, under ABLA_GC_STRESS=1: '$stressed'"
    else
        echo "gc lookup: Windows default, openfail, nomaps and stress skipped (Wine is not installed)"
    fi
fi
# The x86-64 native heap can carry both formats in one registry.
if [[ $(uname -sm) == 'Linux x86_64' ]]; then
    sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
        "$project_root/tests/cases/gc-lookup/compact.ab" > "$out/compact.ab"
    "$compiler" build "$out/compact.ab" -o "$out/compact" --fast --no-cache --stdlib-internals
    for stress in 0 1; do
        mixed=$(ABLA_GC_STRESS=$stress ABLA_COMPACT_HEADERS=1 "$out/compact") ||
            fail "mixed headers, stress=$stress: exit $?, '$mixed'"
        [[ $mixed == 'mixed tracked headers ok' ]] || fail "mixed headers, stress=$stress: '$mixed'"
        legacy=$(ABLA_GC_STRESS=$stress ABLA_COMPACT_HEADERS=0 "$out/compact" legacy) ||
            fail "legacy headers, stress=$stress: exit $?, '$legacy'"
        [[ $legacy == "$mixed" ]] || fail "legacy headers, stress=$stress: '$legacy'"
    done
    # Native blocks resized across 480 bytes, and adopted or freed by another path than the one that made them.
    sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
        "$project_root/tests/cases/gc-lookup/crossing.ab" > "$out/crossing.ab"
    "$compiler" build "$out/crossing.ab" -o "$out/crossing" --fast --no-cache --stdlib-internals
    for runs in 0 1; do
        for setting in ABLA_GC_POISON=1 ABLA_GC_REGIONS=1 ABLA_GC_STRESS=1; do
            crossed=$(env "$setting" ABLA_GC_RUNS=$runs ABLA_COMPACT_HEADERS=1 "$out/crossing") ||
                fail "crossing 480 bytes, runs $runs, $setting: exit $?, '$crossed'"
            [[ $crossed == 'crossing bad 0 misfreed 0 grown 0' ]] || fail "crossing 480 bytes, runs $runs, $setting: '$crossed'"
        done
        crossed=$(ABLA_GC_RUNS=$runs ABLA_COMPACT_HEADERS=0 "$out/crossing" legacy) ||
            fail "crossing 480 bytes, runs $runs, long headers: exit $?, '$crossed'"
    done
    # Texts on both sides of 480 bytes in threads' batches, adopted or freed by the thread after the one that made them.
    sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" \
        "$project_root/tests/cases/gc-lookup/handed.ab" > "$out/handed.ab"
    "$compiler" build "$out/handed.ab" -o "$out/handed" --fast --no-cache --stdlib-internals
    for setting in ABLA_GC_X=0 ABLA_GC_POISON=1 ABLA_GC_STRESS=1; do
        handed=$(env -u ABLA_GC_RUNS "$setting" "$out/handed") || fail "texts handed between threads, $setting: exit $?, '$handed'"
        [[ $handed == 'handed bad 0 grown 0 batches yes' ]] || fail "texts handed between threads, $setting: '$handed'"
    done
fi
echo 'gc lookup: from the registry for payload starts, through the directory for interior pointers, under each forced fallback and under stress'
