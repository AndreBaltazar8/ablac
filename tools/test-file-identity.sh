#!/usr/bin/env bash
# A cached build is keyed by the identity of each external tool it ran (src/file_identity.ab, bootstrapToolIdentity), so the
# identity must change when the tool is replaced, also by a file of the same size with its modification time set back. On Linux the
# status-change time does that. On Windows the runtime's status-change time is the last write time, which a program can set back, so
# there the contents are hashed in. tests/cases/file-identity prints a file's identity; it runs natively, and the Windows runner
# checks the same on Windows (ci.yml, windows-run: file-identity.exe).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/file-identity
rm -rf "$out"
mkdir -p "$out"
out=$(cd "$out" && pwd)
fail() { echo "file identity: $1" >&2; exit 1; }
"$compiler" build tests/cases/file-identity/main.ab -o "$out/identity" --fast --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; fail "the program did not build"; }
printf 'tool version 1\n' > "$out/tool"
touch -d '2020-01-02 03:04:05' "$out/tool"
before=$("$out/identity" "$out/tool")
# Replaced in place, the same size, the modification time set back.
printf 'tool version 2\n' > "$out/tool"
touch -d '2020-01-02 03:04:05' "$out/tool"
after=$("$out/identity" "$out/tool")
[[ $before == "$out/tool:"* ]] || fail "the identity does not name the file: $before"
[[ $before != "$after" ]] || fail "a tool replaced with the same size and modification time kept its identity: $before"
echo "file identity: a tool replaced with the same size and modification time gets a new identity"
