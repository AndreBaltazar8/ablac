#!/usr/bin/env bash
# SecureFile.createOrTruncateFile, writeBuffer and map: a file is written from native memory and mapped read-only through checked
# accessors by ordinary code (tests/cases/file-map: exit 42 and "file-map ok"), and the bytes on disk are the ones written.
set -euo pipefail
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
output_directory="$project_root/build/file-map"
mkdir -p "$output_directory"
work=$(mktemp -d "$output_directory/run.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/sub"
"$compiler" build "$project_root/tests/cases/file-map/main.ab" --no-cache -o "$output_directory/check"
status=0
output=$(FILE_MAP_ROOT="$work" "$output_directory/check") || status=$?
[[ $status == 42 && $output == "file-map ok" ]] || { echo "file-map: exited $status, printed: $output" >&2; exit 1; }
[[ $(stat -c %s "$work/data.bin") == 32 && $(od -An -tx1 -j8 -N4 "$work/data.bin" | tr -d ' ') == efbeadde ]] || { echo "file-map: the file on disk is not what was written" >&2; exit 1; }
echo "file-map: a file written from native memory is mapped read-only and read through checked accessors by ordinary code"
