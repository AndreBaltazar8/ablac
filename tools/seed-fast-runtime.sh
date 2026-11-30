#!/usr/bin/env bash
# tools/seed-fast-runtime.sh [compiler]: ships the prebuilt runtime of --fast builds into this source tree's toolchain
# (fast-runtime-v1 at the root of the tree this script is in, src/toolchain.ab bootstrapFastRuntimeShip), with debug
# information (the default) and without, so that the first --fast build in a fresh cache (every test with its own
# ABLA_CACHE_DIR, a new CI runner) takes the object instead of compiling the runtime. `make ablac` runs it once per
# compiler; the packagers do the same for a toolchain package.
# The entries of an earlier compiler are removed: no compiler but the one that built an entry has its key.
# Only this tree is written: an inherited ABLA_SYSROOT is not used, and the compiler runs without ABLA_STDLIB. Nothing is
# removed unless this is a source tree and fast-runtime-v1 is a directory or absent (not a link or a file). The old
# entries are removed before the new ones are built: if a build then fails, the tree's prebuilt runtime is missing or
# incomplete until a later run succeeds.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$root/build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
# The prebuilt runtime is for native x86-64 Linux programs on an x86-64 Linux host.
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || exit 0
if [[ -n ${ABLA_SYSROOT:-} && ! $ABLA_SYSROOT -ef $root ]]; then
    printf 'seed-fast-runtime: ignoring ABLA_SYSROOT=%q; seeding %q\n' "$ABLA_SYSROOT" "$root" >&2
fi
unset ABLA_STDLIB
# Every check comes before anything is removed.
refuse() { echo "seed-fast-runtime: $1; nothing removed" >&2; exit 1; }
[[ -d $root/stdlib && -d $root/runtime && -f $root/src/orc_main.ab ]] ||
    refuse "$root is not an ablac source tree (stdlib/, runtime/ and src/orc_main.ab)"
shipped=$root/fast-runtime-v1
[[ ! -L $shipped ]] || refuse "$shipped is a symbolic link"
[[ ! -e $shipped || -d $shipped ]] || refuse "$shipped is not a directory"
work=$(mktemp -d "${TMPDIR:-/tmp}/abla-fast-runtime-seed.XXXXXX")
trap 'rm -rf "$work"' EXIT
rm -rf "$root/fast-runtime-v1"
printf 'import "abla/io"\nfun main: int { println("hello"); 0 }\n' > "$work/seed.ab"
for debug in --debug --no-debug; do
    ABLA_SYSROOT=$root ABLA_CACHE_DIR="$work/cache" ABLA_SEED_FAST_RUNTIME=1 \
        "$compiler" build "$work/seed.ab" --fast "$debug" --no-cache -o "$work/seed" ||
        { echo "seed-fast-runtime: the $debug build failed" >&2; exit 1; }
done
records=("$shipped"/*/record)
[[ ${#records[@]} == 2 && -s ${records[0]} && -s ${records[1]} ]] ||
    { echo "seed-fast-runtime: expected two entries in $shipped" >&2; exit 1; }
