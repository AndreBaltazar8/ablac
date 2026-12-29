#!/usr/bin/env bash
# Common release-gate and build preflight. Use the actual static compiler
# bitcode. Only the release build goes on to run the full optimizer.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
data=$here/linux-x86_64
bin=${ABLA_LLVM_TOOLS:?use the development shell}
input=${1:?compiler bitcode}
work=${2:?scratch directory}
passes=${3:?release pass list}
pin() { awk -v key="$1" '$1 == key {print $2}' "$data/manifest"; }
hash() { sha256sum <"$1" | cut -d' ' -f1; }
die() { echo "compiler profile: $*" >&2; exit 1; }
[[ $(printf '%s' "$passes" | sha256sum | cut -d' ' -f1) == "$(pin pipeline)" ]] ||
    die 'unexpected pass list or O1 fallback'
version=$(pin llvm)
[[ -n $version ]] || die "missing LLVM version"
for tool in opt llvm-profdata; do
    "$bin/$tool" --version | awk -v v="$version" '$1 == "LLVM" && $2 == "version" && $3 == v {ok=1} END {exit !ok}' >/dev/null ||
        die "expected $tool $version"
done
for file in training.tsv compiler.proftext; do
    [[ $(hash "$data/$file") == "$(pin "$file")" ]] || die "bad digest for $file"
done
"$here/map.sh" "$input" >"$work/current.tsv"
node "$here/filter.mjs" "$data/training.tsv" "$work/current.tsv" "$data/compiler.proftext" >"$work/current.txt"
"$bin/llvm-profdata" merge -j 1 -o "$work/current.profdata" "$work/current.txt"
"$bin/llvm-profdata" merge --text -o "$work/roundtrip.txt" "$work/current.profdata"
cmp "$work/current.txt" "$work/roundtrip.txt"
printf 'PGO input=%s map=%s profile=%s training=%s\n' \
    "$(hash "$input")" "$(hash "$work/current.tsv")" "$(hash "$work/current.profdata")" \
    "$(pin compiler.proftext)" >"$work/digests"
