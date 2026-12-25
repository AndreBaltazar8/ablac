#!/usr/bin/env bash
# Messages for common mistakes when porting JavaScript.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/port-diagnostics.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
reject() {
    if "$compiler" "$@" >log 2>&1; then echo "unexpected success: $*"; exit 1; fi
}
expect() { grep -F -- "$1" log >/dev/null || { cat log; echo "missing $1"; exit 1; }; }
absent() { if grep -F -- "$1" log >/dev/null; then cat log; exit 1; fi; }

cat >main.ab <<'AB'
import "abla/json"
fun main {
    val config = jsonParse("{}").value
    val limit = config.getInt("limit") ?? 5
    val name = config.getString("name") ?? "untitled"
}
AB
reject --emit-llvm main.ab
expect 'intOrNull(key)'
expect 'stringOrNull(key)'
absent 'Remove `??`'
sed -i 's/getInt/intOrNull/;s/getString/stringOrNull/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null
echo 'class Json { fun getInt(k: string): int = 0 }
fun main { val config = Json(); val n = config.getInt("x") ?? 5 }' >main.ab
reject --emit-llvm main.ab
expect 'Remove `??`'
absent 'intOrNull'

echo 'fun show(name: string?) { if (name) { val s: string = name } }
fun main { show("a") }' >main.ab
reject --emit-llvm main.ab
expect 'name != null && name != ""'
expect '1 total error'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '2 total error'
echo 'fun main {
    val items = [1]
    val counts: Map<string, int> = Map()
    val key = "hi"
    val n = 2
    if (items) return
    if (counts) return
    if (key) return
    if (n) return
}' >main.ab
reject --emit-llvm main.ab
expect 'items.size > 0'
expect 'counts.size > 0'
expect 'key != ""'
expect 'n != 0'
echo 'import "abla/regex"
fun main { val p = $regex("(a)"); val m = p.find("a"); if (m) { val s = m.group(1) } }' >main.ab
reject --emit-llvm main.ab
expect 'm != null'
expect '1 total error'
sed -i 's/if (m)/if (m != null)/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null
