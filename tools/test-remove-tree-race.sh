#!/usr/bin/env bash
# Path.removeTree against a directory swapped for a link while it runs (tests/cases/remove-tree-race): a Perl loop exchanges t/sub (a directory)
# and t/sub.alt (a link to an outside directory) round and round. The control rounds remove with the earlier walk by path and must lose
# outside files (or the swapper did not race and the check is skipped, saying so); removeTree's rounds must lose none.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if ! command -v perl > /dev/null; then echo 'remove tree race: skipped (no perl)'; exit 0; fi
out="$root/build/remove-tree-race"
rm -rf "$out"
mkdir -p "$out"
source="$root/tests/cases/remove-tree-race/main.ab"
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }

# One phase in a fresh directory: the outside files left of 200 after the program's rounds under the swapper.
phase() {
    local work="$out/$1"
    mkdir -p "$work/victim"
    for i in $(seq 200); do printf v > "$work/victim/v$i.txt"; done
    # renameat2 with RENAME_EXCHANGE swaps the two names in one step where the system has it (x86-64 316, AArch64 276); elsewhere three renames.
    (cd "$work" && exec perl -MPOSIX -e '
        my %number = (x86_64 => 316, aarch64 => 276);
        my $exchange = $number{(POSIX::uname())[4]};
        my ($one, $two) = ("t/sub", "t/sub.alt");
        until (-e "stop") {
            if (defined $exchange) { syscall($exchange, -100, $one, -100, $two, 2) }
            else { rename "t/sub", "t/aside"; rename "t/sub.alt", "t/sub"; rename "t/aside", "t/sub.alt" }
        }') &
    local swapper=$!
    local result
    result=$(cd "$work" && timeout 240 "$out/program" "$1" 2>&1) || result="failed: $result"
    touch "$work/stop"; wait "$swapper" || true
    [[ $result == rounds:* ]] || { echo "remove-tree-race: $1: $result" >&2; exit 1; }
    find "$work/victim" -name 'v*.txt' | wc -l
}
control=$(phase control) || exit 1
kept=$(phase removeTree) || exit 1
[[ $kept == 200 ]] || { echo "remove-tree-race: removeTree removed $((200 - kept)) files outside the tree (control lost $((200 - control)))" >&2; exit 1; }
if [[ $control == 200 ]]; then echo 'remove tree race: removeTree lost nothing; skipped as a check: the swapper did not race the control'; exit 0; fi
echo "remove tree race: the walk by path lost $((200 - control)) outside files, removeTree none"
