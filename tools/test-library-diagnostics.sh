#!/usr/bin/env bash
# Consumer-side errors across a public library boundary.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/library-diagnostics.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
reject() {
    if "$compiler" "$@" >log 2>&1; then echo "unexpected success: $*"; exit 1; fi
}
expect() { grep -F -- "$1" log >/dev/null || { cat log; echo "missing $1"; exit 1; }; }
absent() { if grep -F -- "$1" log >/dev/null; then cat log; exit 1; fi; }

cat >api.ab <<'AB'
resource class Receipt(val id: int)
class Page(var n: int)
interface Printer {
    fun emit(var p: Page, own receipt: Receipt, count: int = 1): void
}
AB
echo 'import "api.ab"
class Desk: Printer
fun main {}' >main.ab
reject --emit-llvm main.ab
expect 'needs `fun emit(var p: Page, own receipt: Receipt, count: int): void`'
expect 'api.ab:4:5'
expect 'detail: interface.missing-member:Printer.emit:Desk'
sed -i 's/class Desk: Printer/class Desk: Printer { fun emit(n: int) {} }/' main.ab
reject --emit-llvm main.ab
expect 'detail: interface.member-signature:Printer.emit:Desk'
expect 'api.ab:4:5'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'error[E_SEMANTIC]: interface.member-signature:'
absent 'source[related]'

echo 'interface Root {
    noescape fun output(n: int): void
}' >root.ab
echo 'export import "root.ab"
interface Derived: Root' >derived.ab
echo 'import "derived.ab"
class Child: Derived
fun main {}' >main.ab
reject --emit-llvm main.ab
expect '`noescape fun output(n: int): void`'
expect 'root.ab:2:5'
