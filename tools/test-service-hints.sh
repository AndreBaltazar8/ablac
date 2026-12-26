#!/usr/bin/env bash
# Success flags on library result records and named arguments to automatic copy.
set -euo pipefail
compiler=${1:-build/ablac}
out=build/service-hints
mkdir -p "$out"
refuse() {
    local file=$out/$1.ab
    cat > "$file"
    if "$compiler" --emit-llvm "$file" >/dev/null 2>"$out/$1.log"; then
        echo "accepted $file" >&2
        exit 1
    fi
}
refuse read <<'AB'
import "abla/fs"
fun main: bool = Path("x").readTextResult() is Err
AB
refuse write <<'AB'
import "abla/fs"
fun main: bool = Path("x").writeTextAtomicResult("a") is Ok
AB
refuse json <<'AB'
import "abla/http"
import "abla/http/json"
fun main: int {
    val parsed = httpGet("/").parseJson() ?? return 1
    0
}
AB
refuse propagate <<'AB'
import "abla/http"
import "abla/http/json"
import "abla/result"
fun parse(): Result<int> {
    val parsed = httpGet("/").parseJson() ?? return
    Ok(1)
}
fun main {}
AB
for f in read write; do
    { echo 'import "abla/result"'; cat "$out/$f.ab"; } | refuse "$f-imported"
done
refuse copy <<'AB'
import "abla/http/event"
fun main {
    val options = httpEventServerOptions().copy(maximumRequestBytes = 10)
}
AB
refuse typo <<'AB'
class Point(val left: int, val right: int)
fun main: int = Point(0, 0).copy(rigth = 1).left
AB
refuse local <<'AB'
class FileReadResult(val succeeded: bool, val errorCode: int)
fun main: bool = FileReadResult(true, 0) is Err
AB
refuse written <<'AB'
class User(val age: int) {
    fun copy(n: int): int = n
}
fun main: int = User(3).copy(age = 5)
AB
for f in read write read-imported write-imported; do
    grep -F 'result.succeeded' "$out/$f.log"
    grep -F 'result.errorCode' "$out/$f.log"
done
grep -F 'parsed.succeeded' "$out/propagate.log"
grep -F 'parsed.succeeded' "$out/json.log"
grep -F 'parsed.value' "$out/json.log"
grep -F 'HttpEventServerOptions' "$out/copy.log"
grep -F 'maximumBodyBytes' "$out/copy.log"
grep -F 'Point' "$out/typo.log"
grep -F 'did you mean `right`' "$out/typo.log"
if grep -F 'result.succeeded' "$out/local.log" || grep -F 'field called' "$out/written.log"; then exit 1; fi
