#!/usr/bin/env bash
# W_TRUSTED_UNUSED, opt-in (--warn-unused-trusted): a `trusted fun` (or method) whose body uses nothing that needs trust is named; one that
# calls a trusted-only function or a trusted extern, writes a trusted-only class's field or makes a view from an address is not, and a
# call of another trusted function needs no trust. Without the flag nothing is reported.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/unused-trusted"
mkdir -p "$output_directory"
fail() { echo "unused-trusted: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
log="$output_directory/warn.log"
"$compiler" build "$project_root/tests/cases/unused-trusted/main.ab" -o "$output_directory/program" --no-cache --warn-unused-trusted > "$log" 2>&1 ||
    fail "the case did not build" "$log"
count=$(grep -c 'warning\[W_TRUSTED_UNUSED\]' "$log" || true)
[[ $count == 3 ]] || fail "$count warnings, not 3" "$log"
for name in 'Probe.size' 'plain' 'callsTrusted'; do
    grep -qF -- "\`$name\` is \`trusted\` but uses nothing that needs trust" "$log" || fail "no warning for $name" "$log"
done
for name in addressOf firstByte markClosed viewOf 'Probe.peek'; do
    ! grep -qF -- "\`$name\` is \`trusted\`" "$log" || fail "$name is named but needs trust" "$log"
done
plain="$output_directory/plain.log"
"$compiler" build "$project_root/tests/cases/unused-trusted/main.ab" -o "$output_directory/program" --no-cache > "$plain" 2>&1 || fail "the case did not build" "$plain"
! grep -q W_TRUSTED_UNUSED "$plain" || fail "a warning without --warn-unused-trusted" "$plain"
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 24 ]] || fail "the program exited with $status, not 24"
echo "unused-trusted: a trusted function that needs no trust is named, one that does is not"
