#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
[[ $(uname -s) == Linux ]] || exit 0
mkdir -p build
work=$(mktemp -d "$root/build/release-object-cache.XXXXXX")
trap 'status=$?; if [[ $status == 0 ]]; then rm -rf "$work"; else echo "release object cache logs: $work" >&2; fi' EXIT

# These non-inlined functions cross the native release partition threshold.
# The live LLVM version query selects the raw bitcode path without -g.
node --input-type=module - "$work/base.ab" <<'JS'
import { writeFileSync } from 'node:fs';

const functions = 260;
const lines = ['import "abla/io"', 'import "abla/llvm/orc"', '// Baseline'];
for (let index = 0; index < functions; index++) {
  lines.push(`@noinline fun mix${index}(input: int): int {`, '  var value = input');
  for (let step = 0; step < 224; step++) {
    lines.push(`  value = (value ^ (value << 7)) + ${1009 * (index + 1) + step}`);
  }
  lines.push('  value', '}');
}
lines.push('trusted fun main(): int {', '  var value = llvmLibraryVersion().size');
for (let index = 0; index < functions; index++) lines.push(`  value = mix${index}(value)`);
lines.push('  println("result: ${value}")', '  0', '}');
writeFileSync(process.argv[2], lines.join('\n') + '\n');
JS
cp "$work/base.ab" "$work/main.ab"
cache="$work/cache"
export ABLA_DEBUG=0 ABLA_NATIVE_JOBS=2 ABLA_CODEGEN_CACHE=1
run_build() {
    local name=$1
    shift
    ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" build "$work/main.ab" \
        -o "$work/$name" --cache-dir "$cache" "$@" > "$work/$name.log" 2>&1 ||
        { cat "$work/$name.log" >&2; return 1; }
}
expect_trace() {
    local name=$1 event=$2
    grep -q "^abla-llvm-memory release-object-cache\.$event " "$work/$name.log" ||
        { cat "$work/$name.log" >&2; return 1; }
}
reject_trace() {
    local name=$1 pattern=$2
    if grep -Eq "^abla-llvm-memory ($pattern)" "$work/$name.log"; then
        cat "$work/$name.log" >&2
        return 1
    fi
}

# Concurrent producers may publish the same key. Both outputs must work, and
# the shared record must be complete regardless of which rename wins.
run_build base &
base_pid=$!
peer_status=0
base_status=0
run_build peer || peer_status=$?
wait "$base_pid" || base_status=$?
[[ $peer_status == 0 && $base_status == 0 ]]
grep -q '^abla-llvm-memory release-object-cache\.miss ' "$work/base.log" "$work/peer.log"
cmp "$work/base.o" "$work/peer.o"
cmp "$work/base" "$work/peer"
raw_input=$(find "$cache" -maxdepth 1 -name '*.bc' -print -quit)
[[ -s $raw_input ]]
[[ $(find "$cache/codegen" -name 'release-object-v1-*.o' -print | wc -l) == 1 ]]
cp "$work/base.o" "$work/expected.o"
source tools/cache-member-recovery.sh
release_entries=("$cache"/codegen/release-object-v1-*.o)
recover_release() {
    rm -f "$cache"/native-*.source
    "$compiler" build "$work/main.ab" -o "$work/repaired" --cache-dir "$cache" &&
        cmp "$work/base" "$work/repaired" && cmp "$work/expected.o" "$work/repaired.o"
}
check_cache_member "${release_entries[0]}" "$work/base" recover_release
printf 'caller changed the published object\n' > "$work/base.o"

sed 's,// Baseline,// Comment edit,' "$work/base.ab" > "$work/main.ab"
run_build comment
expect_trace comment hit
grep -q '^abla-llvm-memory frontend.parse.begin ' "$work/comment.log"
cmp "$work/expected.o" "$work/comment.o"
cmp "$work/base" "$work/comment"
run_build unchanged
reject_trace unchanged 'frontend\.parse\.begin|release-object-cache\.'
cmp "$work/comment" "$work/unchanged"

run_build disabled --no-cache
reject_trace disabled 'release-object-cache\.'
cmp "$work/expected.o" "$work/disabled.o"

sed 's/var value = llvmLibraryVersion().size$/var value = llvmLibraryVersion().size + 1/' \
    "$work/base.ab" > "$work/main.ab"
truncate -s 2M "$cache/codegen/old.o"
touch -t 200001010000 "$cache/codegen/old.o"
ABLA_CODEGEN_CACHE_MB=1 run_build logic
expect_trace logic miss
[[ ! -e $cache/codegen/old.o ]]
[[ $("$work/base") == 'result: '* ]]
[[ $("$work/base") != "$("$work/logic")" ]]

# A source line shift must miss even though the program's behavior is unchanged.
cp "$work/base.ab" "$work/main.ab"
run_build debug -g
expect_trace debug miss
{ printf '// Shift debug locations\n'; cat "$work/base.ab"; } > "$work/main.ab"
run_build shifted -g
expect_trace shifted miss
if cmp -s "$work/debug.o" "$work/shifted.o"; then
    echo 'release object cache: debug line shift unexpectedly produced the same object' >&2
    exit 1
fi
[[ $("$work/debug") == "$("$work/shifted")" ]]

echo 'release object cache: concurrent builds, comment hit, logic and debug misses, eviction, and --no-cache parity'
