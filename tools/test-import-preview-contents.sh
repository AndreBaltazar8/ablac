#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output=$("$project_root/tools/compiler-api-test-program.sh" "$compiler")

set +e
ABLA_COMPILER_API_CASE=import-preview-contents ABLA_MAX_MEMORY_MB=256 ABLA_MAX_SECONDS=30 \
    tools/run-limited.sh "$output"
status=$?
set -e

test "$status" -eq 42
# The host object is the syscall layer on macOS only (see
# test-native-platform-boundary.sh).
[[ $(uname -s) == Darwin || ! -e $output.host.o ]]
# These two platform entries are emitted in Abla's LLVM module, as checked
# by test-native-platform-boundary.sh; they are not linked C adapters.
if nm "$output" | awk '{sub(/^_/, "", $3); print $3}' | \
    rg '^(ablaHost|abla_host_|abla_platform_)' | \
    rg -v '^(abla_platform_free|abla_platform_panic)$' >/dev/null; then
    echo "import preview contents unexpectedly linked project C symbols" >&2
    exit 1
fi

echo "import preview contents: the preview and the graph read one version of an imported file"
