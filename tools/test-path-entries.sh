#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=${1:-build/ablac}
mkdir -p build
out=$(mktemp -d build/path-entries.XXXXXXXX)
trap 'chmod 700 "$out/denied"; rm -rf "$out"' EXIT
mkdir "$out"/{empty,denied,items}
chmod 000 "$out/denied"
touch "$out/file" "$out/items/child"
cat > "$out/list.ab" <<'AB'
import "abla/fs"
import "abla/result"
import "abla/io"
import "abla/sys/linux/process"

fun main {
    val dir = Path(linuxEnvironment("SCAN").value)
    val result = dir.entriesResult()
    when (result) {
        is Ok<array<Path>> -> {
            println("ok ${result.value.size}")
            for (p in result.value) println(p.text)
        }
        is Err<array<Path>> -> println("${result.error.code} ${result.error.status} ${result.error.detail}")
    }
}
AB
"$compiler" build "$out/list.ab" -o "$out/list" --fast --no-cache
check() {
    local path=$1 expected=$2
    shift 2
    SCAN="$out/$path" "$@" "$out/list" > "$out/result"
    diff -u <(printf '%s\n' "$expected") "$out/result"
}
check empty 'ok 0'
check items $'ok 1\n'"$out/items/child"
check missing "directory.open 2 $out/missing"
check file "directory.open 20 $out/file"
if (( EUID != 0 )); then check denied "directory.open 13 $out/denied"; fi
if [[ $(uname -s) == Linux ]] && command -v strace >/dev/null; then
    # The first getdents64 returns child. Fail the next read instead of returning EOF.
    check items "directory.read 5 $out/items" strace -qq -e trace=getdents64 \
        -e inject=getdents64:error=EIO:when=2 -o "$out/trace"
    grep -E '^getdents64.* = [1-9][0-9]*$' "$out/trace" >/dev/null
    grep -F 'EIO' "$out/trace" >/dev/null
fi
echo 'path entries: checked directory scans passed'
