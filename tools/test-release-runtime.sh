#!/usr/bin/env bash
# The prebuilt release runtime (ABLA_RELEASE_RUNTIME_OBJECT=1, src/release_runtime.ab,
# docs/design/precompiled-release-runtime.md): a release executable takes the runtime functions its module has unchanged
# from an object optimized once. Checked here, on x86-64 Linux:
#   - the program prints what it prints without the object, and the build took functions from it (its trace);
#   - each writable runtime variable is defined once, in the object, which the program's object uses (#1308's rule);
#   - the executable is the same bytes whether the object came from the cache or was made for the build, and from
#     two caches that each made their own (the producer's output depends only on the compiler);
#   - an object of another compiler, or a record whose header is not this compiler's, is not used.
#
#   tools/test-release-runtime.sh [compiler]
set -euo pipefail

[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || { echo 'test-release-runtime: x86-64 Linux only; skipped'; exit 0; }
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$root/build"
scratch=$(mktemp -d "$root/build/release-runtime.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
fail() { echo "test-release-runtime: $1" >&2; exit 1; }
unset ABLA_RELEASE_RUNTIME_PRODUCE ABLA_KEEP_LLVM_TEXT ABLA_LLVM_OUT_OF_PROCESS
cat > "$scratch/main.ab" <<'ABLA'
import "abla/io"

class Point(val x: int, var y: int)

fun main: int {
    val words: array<string> = []
    val counts: Map<string, int> = Map()
    var points: array<Point> = []
    for (index in 0 until 2000) {
        val word = "w${index % 37}"
        words.append(word)
        counts.set(word, (counts.get(word) ?? 0) + 1)
        points.append(Point(index, index * 2))
        if (points.size > 100) points = []
    }
    var total = 0
    for (word in words) total = total + word.size
    println("${words.size} ${counts.size} ${counts.get("w5") ?? 0} $total ${points.size}")
    0
}
ABLA
expected=$(ABLA_CACHE_DIR="$scratch/off" ABLA_RELEASE_RUNTIME_OBJECT=0 "$compiler" build "$scratch/main.ab" -o "$scratch/off.bin" &&
    "$scratch/off.bin") || fail 'the program did not build or run without the object'

# build <cache> <output>: a release build with the object, its trace in <output>.trace.
build() {
    ABLA_CACHE_DIR=$1 ABLA_RELEASE_RUNTIME_OBJECT=1 ABLA_COMPILER_MEMORY_TRACE=1 \
        "$compiler" build "$scratch/main.ab" -o "$2" 2> "$2.trace" > /dev/null || { cat "$2.trace" >&2; fail "the build of $2 failed"; }
}
build "$scratch/a" "$scratch/a.bin"
[[ $("$scratch/a.bin") == "$expected" ]] || fail "with the object the program printed $("$scratch/a.bin" | head -2), not $expected"
grep 'release-runtime.produce' "$scratch/a.bin.trace" > /dev/null || fail 'the first build made no object'
taken=$(grep -o 'release-runtime.hit:[0-9]*' "$scratch/a.bin.trace" | cut -d: -f2)
[[ -n $taken && $taken -gt 50 ]] || fail "the build took ${taken:-no} functions from the object"
objects=("$scratch"/a/release-runtime-v1/*/runtime.o)
[[ ${#objects[@]} == 1 && -s ${objects[0]} ]] || fail 'no runtime object in the cache'

source "$root/tools/cache-member-recovery.sh"
recover_runtime() {
    ABLA_CACHE_DIR="$scratch/a" ABLA_RELEASE_RUNTIME_OBJECT=1 \
        "$compiler" build "$scratch/main.ab" -o "$scratch/repaired" &&
        cmp "$scratch/a.bin" "$scratch/repaired"
}

# One definition each: the program's object (the cached whole-program object that links the runtime) defines none of the
# runtime variables the runtime object defines, and uses some of them.
programs=("$scratch"/a/*.release-runtime.o)
[[ ${#programs[@]} == 1 && -s ${programs[0]} ]] || fail "expected one program object built against the runtime, found ${#programs[@]}"
check_cache_member "${programs[0]}" "${objects[0]}" recover_runtime
writable() { nm --defined-only "$1" | awk '$2 ~ /^[dDbB]$/ && $3 ~ /^abla_global_/ { print $3 }' | sort -u; }
writable "${objects[0]}" > "$scratch/object.globals"
writable "${programs[0]}" > "$scratch/program.globals"
[[ -s $scratch/object.globals ]] || fail 'the runtime object defines no runtime variable'
both=$(comm -12 "$scratch/object.globals" "$scratch/program.globals")
[[ -z $both ]] || fail "runtime variables defined in both the program and the runtime object: $(head -3 <<< "$both")"
nm --undefined-only "${programs[0]}" | awk '$2 ~ /^abla_global_/ { print $2 }' | sort -u > "$scratch/program.uses"
[[ -n $(comm -12 "$scratch/object.globals" "$scratch/program.uses") ]] || fail "the program uses none of the object's runtime variables"

# The same executable from a warm cache and from a second cache that makes its own object.
rm -f "$scratch"/a/*.release-runtime.o
build "$scratch/a" "$scratch/a2.bin"
! grep 'release-runtime.produce' "$scratch/a2.bin.trace" > /dev/null || fail 'a warm cache made the object again'
cmp "$scratch/a.bin" "$scratch/a2.bin" > /dev/null || fail 'the warm cache gave another executable'
build "$scratch/b" "$scratch/b.bin"
cmp "$scratch/a.bin" "$scratch/b.bin" > /dev/null || fail 'two caches gave two executables'
cmp "${objects[0]}" "$scratch"/b/release-runtime-v1/*/runtime.o > /dev/null || fail 'two producers made two objects'

runtime_directory=$(dirname "${objects[0]}")
check_cache_member "${objects[0]}" "${programs[0]}" recover_runtime
check_cache_member "$runtime_directory/inline.bc" "${objects[0]}" recover_runtime
check_cache_member "$runtime_directory/record" "$scratch/main.ab" recover_runtime
check_cache_member "$runtime_directory/complete" "$runtime_directory/record" recover_runtime

# Another compiler's record is never used: rewrite the header's key, and the build makes its own object again.
record=$(dirname "${objects[0]}")/record
sed -i '1s/ [^ ]*$/ 0000000000000000/' "$record"
rm -f "$scratch"/a/*.release-runtime.o "$scratch"/a/*.lto-v2*
build "$scratch/a" "$scratch/a3.bin"
grep 'release-runtime.produce' "$scratch/a3.bin.trace" > /dev/null || fail 'a record of another compiler was used'
cmp "$scratch/a.bin" "$scratch/a3.bin" > /dev/null || fail 'the remade object gave another executable'
echo "test-release-runtime: $taken functions from the object, the same output and executable, each runtime variable defined once"
