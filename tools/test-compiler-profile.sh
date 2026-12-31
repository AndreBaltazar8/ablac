#!/usr/bin/env bash
# The release-only opt driver must reject profile errors, including the
# compiler's automatic second try with an unprofiled O1 pipeline.
set -euo pipefail
export LC_ALL=C
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo 'compiler profile: Linux x86-64 only'; exit 0; }
cd "$(dirname "$0")/.."
dir=tools/compiler-profile
data=$dir/linux-x86_64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "compiler profile: $*" >&2; exit 1; }
reject() {
    local reason=$1
    shift
    if "$@" >"$work/out" 2>"$work/error"; then fail "accepted $reason"; fi
    grep -Fq "$reason" "$work/error" || { cat "$work/error" >&2; fail "wrong failure for $reason"; }
}
filter() { node "$dir/filter.mjs" "$work/base" "$work/current" "$work/counts"; }

cp "$data/training.tsv" "$work/base"
cp "$data/compiler.proftext" "$work/counts"
cp "$work/base" "$work/current"
filter >"$work/out"
cmp "$work/counts" "$work/out"
# Use two counts in the hot record. A changed key plus twelve cold names
# may disappear when exactly 95% of the weight remains.
printf 'hot\t1\t2\n' >"$work/base"
printf '# IR level Instrumentation Flag\n:ir\nhot\n# Func Hash:\n1\n# Num Counters:\n2\n# Counter Values:\n9000000000000000000\n500000000000000000\n\n' >"$work/counts"
printf 'changed\n# Func Hash:\n2\n# Num Counters:\n1\n# Counter Values:\n500000000000000000\n\n' >>"$work/counts"
printf 'hot\t1\t2\nchanged\t3\t1\n' >"$work/current"
for i in {1..12}; do
    printf 'gone%s\t1\t1\n' "$i" >>"$work/base"
    printf 'new%s\t1\t1\n' "$i" >>"$work/current"
done
printf 'changed\t2\t1\n' >>"$work/base"
filter >"$work/out" 2>"$work/log"
grep -q '13 dropped, 12 new' "$work/log"
grep -q '95.0000% retained' "$work/log"
[[ $(grep -c '^PGO drop ' "$work/log") == 10 ]]
grep -q '^PGO drop changed 500000000000000000 ' "$work/log"
if grep -qx changed "$work/out"; then fail 'changed key still present'; fi
# One additional lost count is below the cutoff, beyond double precision.
sed -i '/^changed$/,$s/500000000000000000/500000000000000001/' "$work/counts"
reject 'retrain with tools/compiler-profile/train.sh' filter
cp "$data/training.tsv" "$work/base"
cp "$data/compiler.proftext" "$work/counts"
cp "$work/base" "$work/current"
head -1 "$work/base" >>"$work/current"
reject 'duplicate name' filter
cp "$work/base" "$work/current"
sed -i '9s/.*/-1/' "$work/counts"
reject 'invalid profile integer' filter
sed '6s/.*/bad label/' "$data/compiler.proftext" >"$work/counts"
reject 'malformed profile' filter
cat "$data/compiler.proftext" >"$work/counts"
awk 'NR >= 3 {print; if (!length) exit}' "$data/compiler.proftext" >"$work/record"
cat "$work/record" >>"$work/counts"
reject 'duplicate name' filter

export profile_work=$work profile_bin=$work
reject 'O1 fallback' "$dir/use-opt.sh" -preserve-bc-uselistorder=false '-passes=default<O1>,globaldce' \
    --discard-value-names test.preopt.bc -o test.prepartition.bc
reject 'unexpected opt invocation' "$dir/use-opt.sh" '-passes=default<O1>,globaldce' \
    --discard-value-names test.preopt.bc -o test.prepartition.bc
echo 'compiler profile: canonical text, weight threshold, malformed data, duplicate and fallback checks passed'
