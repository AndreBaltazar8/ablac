#!/usr/bin/env bash
# A hosted release executable's relocatable object sidecar (`<output>.o`) is built
# only on request: a default build writes none, `--sidecar` (or ABLA_SIDECAR=1)
# writes it, `--no-sidecar` declines it whatever the environment asks, and the
# executable is byte-identical either way.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/sidecar-test"
rm -rf "$output_directory"
mkdir -p "$output_directory"
source="$project_root/tests/cases/build-removed-outputs/hosted.ab"
program="$output_directory/program"

fail() {
    echo "sidecar: $1" >&2
    exit 1
}

"$compiler" build "$source" -o "$program" --no-cache
[[ ! -e $program.o ]] || fail "a default release build wrote $program.o"
cp "$program" "$output_directory/default"
# A held Linux release links the LTO object on both a miss and a hit.
# An unrelated file is not proof that we published IR at that path.
if [[ $(uname -s) == Linux ]]; then
    text_cache="$output_directory/text-cache"
    ordinary="$output_directory/ordinary"
    for pass in cold warm; do
        "$compiler" build "$source" --cache-dir "$text_cache" -o "$ordinary"
        [[ ! -e $ordinary.ll ]] || fail "$pass build published unsolicited IR"
        [[ -z $(find "$text_cache" -name 'native-*.ll' -print -quit) ]] ||
            fail "$pass build cached unsolicited IR"
        cmp "$program" "$ordinary"
    done
    printf 'unrelated\n' >"$ordinary.ll"
    "$compiler" build "$source" --cache-dir "$text_cache" -o "$ordinary"
    grep -qx unrelated "$ordinary.ll" || fail "build changed an unrelated file"
    ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$source" --cache-dir "$text_cache" -o "$ordinary"
    ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$source" --cache-dir "$output_directory/cold" -o "$ordinary.cold"
    grep -q '^define ' "$ordinary.ll" || fail "missing requested IR"
    cmp "$ordinary.ll" "$ordinary.cold.ll"
fi

"$compiler" build "$source" -o "$program" --no-cache --sidecar
[[ -s $program.o ]] || fail "--sidecar wrote no $program.o"
cmp -s "$program" "$output_directory/default" ||
    fail "the executable differs with the sidecar"

rm -f "$program.o"
ABLA_SIDECAR=1 "$compiler" build "$source" -o "$program" --no-cache
[[ -s $program.o ]] || fail "ABLA_SIDECAR=1 wrote no $program.o"

ABLA_SIDECAR=1 "$compiler" build "$source" -o "$program" --no-cache --no-sidecar
[[ ! -e $program.o ]] || fail "--no-sidecar kept $program.o"
cmp -s "$program" "$output_directory/default" ||
    fail "the executable differs without the sidecar"

# Through the cache too: a default build after a --sidecar one (whose entry it reuses) is the default executable.
cache="$output_directory/cache"
"$compiler" build "$source" -o "$program" --cache-dir "$cache" --sidecar
cmp -s "$program" "$output_directory/default" || fail "a cached --sidecar build's executable differs"
"$compiler" build "$source" -o "$program" --cache-dir "$cache"
cmp -s "$program" "$output_directory/default" ||
    fail "a default build after a cached --sidecar one differs"

# A --fast build with the fast runtime object (x86-64 Linux) links the program's object and the runtime's: its sidecar,
# the two merged, is built only on request too. (Elsewhere the program's object is the sidecar and the link's input.)
if [[ $(uname -s) == Linux && $(uname -m) == x86_64 && ${ABLA_FAST_RUNTIME_OBJECT:-} != 0 ]]; then
    fast_cache="$output_directory/fast-cache"
    rm -f "$program.o"
    "$compiler" build "$source" -o "$program" --fast --cache-dir "$fast_cache" --no-cache
    [[ ! -e $program.o ]] || fail "a default --fast build wrote $program.o"
    cp "$program" "$output_directory/fast-default"
    "$compiler" build "$source" -o "$program" --fast --cache-dir "$fast_cache" --no-cache --sidecar
    [[ -s $program.o ]] || fail "--fast --sidecar wrote no $program.o"
    cmp -s "$program" "$output_directory/fast-default" || fail "the --fast executable differs with the sidecar"
    "$compiler" build "$source" -o "$program" --fast --cache-dir "$fast_cache" --no-cache
    [[ ! -e $program.o ]] || fail "a default --fast build kept the earlier sidecar"
fi

echo "sidecar: built only on request (--sidecar, ABLA_SIDECAR=1), --fast too; the executable is the same either way"
