#!/usr/bin/env bash
# The DNS resolver against crafted replies from a fake name server on 127.0.0.1 (tools/fuzz/dns/fake-dns.mjs, UDP and TCP, one case per
# query name; tests/cases/dns-malformed resolves each): name compression loops and pointers out of range, label and name limits, truncated
# records and RDLENGTH, replies with another identifier, question, type, class or source port, TC answered again over TCP, CNAME chains in
# any order, loops and over-long chains, response codes, a TTL with its top bit set and a label holding a dot. Each verdict must be one the
# case allows. Needs node (shell.nix has it); without it the test says so.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
node=$(command -v node || true)
if [[ -z $node ]]; then echo 'dns malformed: skipped (no node for the fake server)'; exit 0; fi
out="$root/build/dns-malformed"
rm -rf "$out"
mkdir -p "$out"
"$compiler" build "$root/tests/cases/dns-malformed/main.ab" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
"$node" "$root/tools/fuzz/dns/fake-dns.mjs" "$out" & fake=$!
trap 'touch "$out/stop"; wait "$fake" 2>/dev/null || true' EXIT
for _ in $(seq 100); do [[ -s $out/port ]] && break; sleep 0.1; done
[[ -s $out/port ]] || { echo "dns-malformed: the fake server did not start" >&2; exit 1; }
timeout 200 "$out/program" "$out/expected.tsv" "$(cat "$out/port")" > "$out/got.tsv"
result=$(join -t $'\t' <(sort -k1,1 "$out/expected.tsv") <(sort -k1,1 "$out/got.tsv") | awk -F'\t' '
    { n = split($3, allowed, "|"); ok = 0; for (i = 1; i <= n; i++) if ($4 == allowed[i]) ok = 1
      if (ok) same++; else { bad++; print "  " $1 " " $2 ": expected " $3 ", got " $4 } }
    END { print (same + 0) " as expected, " (bad + 0) " not" }')
cases=$(wc -l < "$out/expected.tsv")
[[ $result == "$cases as expected, 0 not" ]] || { echo "dns-malformed:" >&2; echo "$result" >&2; exit 1; }
echo "dns malformed: $cases crafted replies, each resolved as its case allows"
