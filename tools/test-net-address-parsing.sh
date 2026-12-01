#!/usr/bin/env bash
# Numeric socket address parsing (tests/cases/net-address-parsing): IPv4 octets with a leading zero are refused, and an IPv6 address
# may end in a dotted IPv4 address (v4-mapped and NAT64 forms), read with the IPv4 rules.
#
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/net-address-parsing"
rm -rf "$out"
mkdir -p "$out"
source="$root/tests/cases/net-address-parsing/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(timeout 60 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "net-address-parsing: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'net address parsing: no leading zeros in IPv4, dotted IPv4 at the end of IPv6'
