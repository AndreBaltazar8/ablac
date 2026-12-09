#!/usr/bin/env bash
# The editor types a subparser's expansion from the last build's record (src/subparser_record.ab), and only from a current one.
# usage: tools/test-subparser-record.sh COMPILER
set -u
compiler="${1:?usage: test-subparser-record.sh COMPILER}"
case "$compiler" in /*) ;; *) compiler="$PWD/$compiler" ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ABLA_CACHE_DIR="$work/cache" ABLA_DEBUG=0
failed=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', expected '$3'"; failed=1; fi; }
fresh() { rm -rf "$work/p"; mkdir -p "$work/p"; cp "$root"/tests/subparser-record/*.ab "$work/p/"; printf 'name = "record"\nentry = "main.ab"\ncompileCapabilities = []\n' > "$work/p/abla.toml"; }
ask() { (cd "$work/p" && node "$root/tests/subparser-record/run.mjs" "$compiler" "$work/p" 2>/dev/null | tr '\n' ' '); }
record() { find "$ABLA_CACHE_DIR" -name '*.subparsers' 2>/dev/null | head -1; }

fresh
check "no record: opaque" "$(ask)" "call - false bound - false field - false "
(cd "$work/p" && "$compiler" build main.ab -o "$work/main" --fast > "$work/build.log" 2>&1) || { cat "$work/build.log"; exit 1; }
[ -n "$(record)" ] || { echo "FAIL the build recorded nothing"; cat "$work/build.log"; exit 1; }
check "record: typed, from the last build" "$(ask)" "call - true bound Shape true field int false "

# What the record was made of changes: it is refused, and the value is opaque again.
echo "class Shape(val sides: string)" > "$work/p/contract.ab"
echo 'fun makeShape(sides: int): Shape = Shape("x")' >> "$work/p/contract.ab"
check "contract edited: opaque" "$(ask)" "call - false bound - false field - false "
cp "$root/tests/subparser-record/contract.ab" "$work/p/contract.ab"
check "contract restored: typed" "$(ask)" "call - true bound Shape true field int false "
sed -i 's/\$shape(3)/$shape(4)/' "$work/p/main.ab"
check "call text edited: opaque" "$(ask)" "call - false bound - false field - false "
cp "$root/tests/subparser-record/main.ab" "$work/p/main.ab"
echo "// edited" >> "$work/p/handler.ab"
check "handler module edited: opaque" "$(ask)" "call - false bound - false field - false "
cp "$root/tests/subparser-record/handler.ab" "$work/p/handler.ab"

# A partial, an empty and a garbled record are misses, never a wrong type.
file=$(record); good="$work/good.record"; cp "$file" "$good"
head -c $(( $(stat -c %s "$good") / 2 )) "$good" > "$file"
check "truncated record: opaque" "$(ask)" "call - false bound - false field - false "
: > "$file"
check "empty record: opaque" "$(ask)" "call - false bound - false field - false "
{ head -c 100 "$good"; printf 'garbage'; tail -c +108 "$good"; } > "$file"
check "garbled record: opaque" "$(ask)" "call - false bound - false field - false "
cp "$good" "$file"
check "intact record again: typed" "$(ask)" "call - true bound Shape true field int false "
exit $failed
