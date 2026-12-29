#!/usr/bin/env bash
# Private opt driver, only for the Linux x86-64 static compiler link.
set -euo pipefail
export LC_ALL=C
die() { echo "compiler profile: $*" >&2; exit 1; }
hash() { sha256sum <"$1" | cut -d' ' -f1; }
here=$(dirname "$(realpath "$0")")
data=$here/linux-x86_64
work=${profile_work:?}
bin=${profile_bin:?}
# bootstrapPrepareSplitLlvm retries failed opt runs at O1. A failure must
# stay a failure, even if the second pipeline would produce a working tool.
[[ $# == 5 && $1 == -passes=* && $2 == --discard-value-names &&
   $3 == *.preopt.bc && $4 == -o && $5 == *.prepartition.bc ]] || die 'unexpected opt invocation'
passes=${1#-passes=}
pin() { awk -v key="$1" '$1 == key {print $2}' "$data/manifest"; }
[[ $(printf '%s' "$passes" | sha256sum | cut -d' ' -f1) == "$(pin pipeline)" ]] ||
    die 'unexpected pass list or O1 fallback'
for file in training.tsv compiler.proftext; do
    [[ $(hash "$data/$file") == "$(pin "$file")" ]] || die "bad digest for $file"
done
ABLA_LLVM_TOOLS=$bin "$here/map.sh" "$3" >"$work/current.tsv"
node "$here/filter.mjs" "$data/training.tsv" "$work/current.tsv" "$data/compiler.proftext" >"$work/current.txt"
"$bin/llvm-profdata" merge -j 1 -o "$work/current.profdata" "$work/current.txt"
"$bin/llvm-profdata" merge --text -o "$work/roundtrip.txt" "$work/current.profdata"
cmp "$work/current.txt" "$work/roundtrip.txt"
# opt can diagnose discarded counts without returning failure.
status=0
"$bin/opt" --disable-vp --fatal-warnings --no-pgo-warn-mismatch=false \
    --no-pgo-warn-mismatch-comdat-weak=false "--pgo-test-profile-file=$work/current.profdata" \
    "-passes=pgo-instr-use,$passes" "${@:2}" 2>"$work/diagnostics" || status=$?
if ((status)) || [[ -s $work/diagnostics ]]; then
    cat "$work/diagnostics" >&2
    die 'profile use failed or emitted diagnostics'
fi
[[ -s $5 ]] || die 'missing optimized bitcode'
printf 'PGO input=%s map=%s profile=%s training=%s\n' \
    "$(hash "$3")" "$(hash "$work/current.tsv")" "$(hash "$work/current.profdata")" \
    "$(pin compiler.proftext)" >"$work/proof"
