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
tail -n +9 "$work/base" >"$work/current"
for i in {1..8}; do printf 'new%s\t1\t1\n' "$i"; done >>"$work/current"
filter >"$work/out" 2>"$work/log"
grep -q '8 dropped, 8 new' "$work/log"
! cmp -s "$work/counts" "$work/out" || fail 'dropped records still present'
printf 'new9\t1\t1\n' >>"$work/current"
reject 'exceeds budget' filter
tail -n +10 "$work/base" >"$work/current"
reject 'exceeds budget' filter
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
reject 'O1 fallback' "$dir/use-opt.sh" '-passes=default<O1>,globaldce' \
    --discard-value-names test.preopt.bc -o test.prepartition.bc
echo 'compiler profile: canonical text, drift budget, malformed data, duplicate and fallback checks passed'
