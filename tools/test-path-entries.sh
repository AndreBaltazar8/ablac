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
import "abla/fs/result"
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
# The destination must never be replaced, even if it is a dangling symlink
# or another writer creates it while this process is moving its file.
cat > "$out/move.ab" <<'AB'
import "abla/fs"
import "abla/fs/result"
import "abla/result"
import "abla/io"
import "abla/process/arguments"

fun main {
    val result = Path(processArgument(0)).moveToExclusiveResult(Path(processArgument(1)))
    when (result) {
        is Ok<void> -> println("ok")
        is Err<void> -> println("${result.error.code} ${result.error.status} ${result.error.detail}")
    }
}
AB
"$compiler" build "$out/move.ab" -o "$out/move" --fast --no-cache
(
    cd "$out"
    printf a >a
    printf b >b
    [[ $(./move missing b2) == 'move.failed 2 missing' ]]
    [[ $(./move a b) == 'move.exists 17 b' && $(cat a) == a && $(cat b) == b ]]
    ln -s missing link
    [[ $(./move a link) == 'move.exists 17 link' && -L link && -f a ]]
    if [[ $(uname -s) == Linux ]]; then
        mkdir tree
        [[ $(./move tree tree/child) == "move.unsupported 22 tree/child" && -d tree && ! -e tree/child ]]
    fi
    if [[ $(uname -s) == Linux ]] && command -v strace >/dev/null; then
        [[ $(strace -qq -e inject=renameat2:error=ENOSYS -o trace ./move a new) == 'move.unsupported 38 new' ]]
        [[ -f a && ! -e new ]]
    fi
    ./move a parent/won >first &
    pid=$!
    ./move b parent/won >second
    wait "$pid"
    if [[ $(cat first) == ok ]]; then
        [[ $(cat second) == 'move.exists 17 parent/won' && ! -e a && $(cat b) == b && $(cat parent/won) == a ]]
    else
        [[ $(cat first) == 'move.exists 17 parent/won' && $(cat second) == ok && ! -e b && $(cat a) == a && $(cat parent/won) == b ]]
    fi
)
# abla/fs reaches most programs: it must leave the names of abla/result to them.
cat > "$out/names.ab" <<'AB'
import "abla/fs"
import "abla/http"
import "abla/io"

class Failure(val why: string)
class Ok(val value: int)
class Err(val value: int)
fun failed(stage: string, detail: string): int {
    println("$stage: $detail")
    Ok(1).value + Err(1).value + Failure("no").why.size
}
fun main: int = if (failed("mine", "not the library's") == 4) 0 else 1
AB
"$compiler" build "$out/names.ab" -o "$out/names" --fast --no-cache
"$out/names" | grep -Fx "mine: not the library's" >/dev/null
echo 'path entries: checked directory scans passed'
