#!/usr/bin/env bash
# The host.ab stored beside the prebuilt runtime, which every --fast program compiles in place of the library's
# (src/fast_runtime.ab, bootstrapFastRuntimeView): it leaves out the functions bootstrapFastRuntimeUnneeded lists.
# 1. Every listed function exists, and nothing outside the runtime names one. The compiler calls some runtime functions by
#    names it builds, always from a "Host..." part that it spells out, so a word that ends in that part counts too.
# 2. The stored file leaves listed functions out, and each function it has a body for is on its line in the library.
# 3. A panic inside the runtime is reported on the line of the library that raised it.
# 4. Programs with threads, regions, maps, a C library and TLS build and run.
# 5. A program that names a function that is left out gets an error.
#
#   tools/test-fast-runtime-view.sh [compiler]
set -euo pipefail

[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || exit 0
# Not resolved: build/ablac is a link to the launcher, which looks for the compiler beside the link.
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
mkdir -p build
scratch=$(mktemp -d "$root/build/fast-runtime-view.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export ABLA_CACHE_DIR=$scratch/cache ABLA_DEBUG=1 LC_ALL=C
unset ABLA_FAST_RUNTIME_OBJECT ABLA_KEEP_LLVM_TEXT ABLA_LLVM_OUT_OF_PROCESS ABLA_FAST_PRUNE
fail() { echo "test-fast-runtime-view: $*" >&2; exit 1; }
host=stdlib/abla/runtime/platform/host.ab

# 1. The list against the sources. Comment lines are not uses; a file under review may be new and untracked.
sed -n '/^private val bootstrapFastRuntimeUnneeded/,/^]/p' src/fast_runtime.ab | sed -n 's/^    "\(.*\)",\{0,1\}$/\1/p' > "$scratch/list"
[[ $(wc -l < "$scratch/list") -ge 50 ]] || fail "cannot read the list in src/fast_runtime.ab"
# The files the runtime is made of: host.ab and those the producer joins to it, with their short forms.
runtime=("$host")
for name in thread-blocks region-scan background; do
    for file in "stdlib/abla/runtime/platform/$name.ab" "stdlib/abla/runtime/platform/$name-idle.ab"; do [[ ! -f $file ]] || runtime+=("$file"); done
done
grep -ohE '\bfun __ablaRuntime[A-Za-z0-9_]+' "${runtime[@]}" | sed 's/^fun __ablaRuntime//' | sort -u > "$scratch/declared"
missing=$(sort -u "$scratch/list" | comm -23 - "$scratch/declared")
[[ -z $missing ]] || fail "listed but not in the runtime: $missing"
sources() {
    local skip=()
    for file in "${runtime[@]}"; do skip+=(! -path "$file"); done
    find src stdlib tests tools -type f \( -name '*.ab' -o -name '*.sh' -o -name '*.mjs' -o -name '*.c' -o -name '*.cpp' -o -name '*.tsv' -o -name '*.txt' \) \
        "${skip[@]}" ! -path src/fast_runtime.ab ! -path 'tools/compiler-profile/*' \
        ! -path 'tools/test-fast-runtime-view.sh' ! -path '*/build/*' -print0
}
# uses LIST: the listed names that end a word of a source, one "name file" per line.
uses() {
    sources | xargs -0 awk -v list="$1" '
        BEGIN { while ((getline name < list) > 0) listed[name] = 1 }
        /^[[:space:]]*(\/\/|#)/ { next }
        {
            n = split($0, words, /[^A-Za-z0-9_]+/)
            for (i = 1; i <= n; i++) {
                word = words[i]
                sub(/^.*ablaRuntime/, "", word)
                if (!(word in listed)) { at = match(word, /Host[A-Z]/); if (at) word = substr(word, at) }
                if (word in listed && !((word, FILENAME) in seen)) { seen[word, FILENAME] = 1; print word, FILENAME }
            }
        }'
}
uses "$scratch/list" > "$scratch/uses"
[[ ! -s $scratch/uses ]] || fail "listed functions that a source names; take them off the list: $(head -5 "$scratch/uses")"
# The search finds a name when there is one.
echo HostHeapVerify > "$scratch/control"
uses "$scratch/control" > "$scratch/uses"
grep -q 'heap-allocator' "$scratch/uses" || fail "the search for uses finds none of a function that the tests call"

# 2 and 3. A program that runs out of its memory limit.
cat > "$scratch/limit.ab" <<'ABLA'
import "abla/io"
import "abla/memory"

fun main: int {
    memorySetLimit(2000000)
    val kept: array<string> = []
    for (index in 0 until 1000000) kept.append("kept-${index}-with-some-padding-to-make-it-longer")
    println("${kept.size}")
    0
}
ABLA
"$compiler" build "$scratch/limit.ab" --fast -o "$scratch/limit"
stored=("$ABLA_CACHE_DIR"/fast-runtime-v1/*/host.ab)
[[ ${#stored[@]} == 1 && -s ${stored[0]} ]] || fail "the build used no prebuilt runtime"
left=$(sed 's/.*/fun __ablaRuntime&(/' "$scratch/list" | grep -cFf - "${stored[0]}" || true)
[[ $left -lt $(($(wc -l < "$scratch/list") / 2)) ]] || fail "the stored host.ab has $left lines that declare a listed function"
# name line, for functions whose declaration ends in a body.
bodies() { awk '/^[^\/]*fun __ablaRuntime[A-Za-z0-9_]+\(.*\{/ && !/extern:"c"/ { match($0, /__ablaRuntime[A-Za-z0-9_]+/); print substr($0, RSTART, RLENGTH), NR }' "$1" | sort; }
bodies "$host" > "$scratch/library.lines"
bodies "${stored[0]}" > "$scratch/stored.lines"
[[ $(comm -12 "$scratch/library.lines" "$scratch/stored.lines" | wc -l) -ge 50 ]] || fail "too few functions of the stored host.ab to compare"
join "$scratch/stored.lines" "$scratch/library.lines" | awk '$2 != $3' > "$scratch/moved"
[[ ! -s $scratch/moved ]] || fail "functions on another line than in $host (name, stored, library): $(head -3 "$scratch/moved")"

status=0
"$scratch/limit" > "$scratch/limit.out" 2>&1 || status=$?
[[ $status == 101 ]] || fail "the program did not stop at its memory limit (exit $status)"
"$compiler" symbolize "$scratch/limit" "$scratch/limit.out" > "$scratch/limit.trace" 2>&1
line=$(sed -n 's/.*HostRecallForAllocation at .*platform\/host\.ab:\([0-9]*\):.*/\1/p' "$scratch/limit.trace" | head -1)
[[ -n $line ]] || fail "no frame of the allocation in the report: $(cat "$scratch/limit.trace")"
[[ $(sed -n "${line}p" "$host") == *'memory limit exceeded'* ]] ||
    fail "the report names line $line of $host, which is: $(sed -n "${line}p" "$host")"

# 4. What else a program brings with it, one build each.
mkdir "$scratch/programs"
cat > "$scratch/programs/threads.ab" <<'ABLA'
import "abla/channel"
import "abla/io"

fun main: int {
    val results = Channel<int>(4)
    for (part in 0 until 4) thread { results.send(part) }
    var total = 0
    for (part in 0 until 4) total += results.receive() ?? 0
    println("$total")
    0
}
ABLA
echo 6 > "$scratch/programs/threads.expected"
cat > "$scratch/programs/regions.ab" <<'ABLA'
import "abla/io"
import "abla/memory"

fun main: int {
    var total = 0
    for (round in 0 until 50) {
        region {
            val words: array<string> = []
            for (index in 0 until 200) words.append("word-${index}")
            total += words.join(" ").size
        }
    }
    println("$total")
    0
}
ABLA
echo 84450 > "$scratch/programs/regions.expected"
cat > "$scratch/programs/maps.ab" <<'ABLA'
import "abla/io"

fun main: int {
    val sizes: Map<string, int> = Map()
    for (index in 0 until 5000) sizes.set("key-${index % 700}", index)
    var total = 0
    for (index in 0 until 700) total += sizes.get("key-${index}") ?? 0
    println("${sizes.size} $total")
    0
}
ABLA
echo '700 3254650' > "$scratch/programs/maps.expected"
cat > "$scratch/programs/clibrary.ab" <<'ABLA'
import "abla/io"

trusted noescape extern:"c" fun labs(value: int): int
trusted fun magnitude(value: int): int = labs(value)

fun main: int {
    println("${magnitude(-42)} ${"kept".size}")
    0
}
ABLA
echo '42 4' > "$scratch/programs/clibrary.expected"
cat > "$scratch/programs/tls.ab" <<'ABLA'
import "abla/io"
import "abla/platform/host/tls"

// Port 1 of this host: the client and all it needs are linked, and the connection is refused.
fun main: int {
    println(if (ablaHostTlsOpenWithCa("localhost", 1, 2000, "/dev/null") < 0) "refused" else "connected")
    0
}
ABLA
echo refused > "$scratch/programs/tls.expected"
for expected in "$scratch"/programs/*.expected; do
    program=${expected%.expected}
    "$compiler" build "$program.ab" --fast -o "$program" > "$program.log" 2>&1 || fail "$(basename "$program") does not build: $(grep -m3 error "$program.log")"
    "$program" > "$program.out" 2>&1 || fail "$(basename "$program") failed: $(head -3 "$program.out")"
    cmp "$expected" "$program.out" || fail "$(basename "$program") printed the wrong text"
done

# 5. A name that is left out is an error that says it, not a link to something else.
name=__ablaRuntime$(grep -m1 '^HostHeap' "$scratch/list")
cat > "$scratch/internal.ab" <<ABLA
import "abla/io"

fun main: int {
    val address = $name
    println("linked")
    0
}
ABLA
if "$compiler" build "$scratch/internal.ab" --fast --stdlib-internals -o "$scratch/internal" > "$scratch/internal.log" 2>&1; then
    fail "a program that names $name builds"
fi
grep -q "$name" "$scratch/internal.log" || fail "the error does not say $name: $(cat "$scratch/internal.log")"
echo "test-fast-runtime-view: the stored host.ab leaves out $(($(wc -l < "$scratch/list") - left)) functions and keeps the others on their lines"
