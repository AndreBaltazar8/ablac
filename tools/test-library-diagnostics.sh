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

echo 'fun issueTicket(): int = 1
private fun issueSecret(): int = 2' >tickets.ab
echo 'fun issueHidden(): int = 3' >internal.ab
echo 'export import "tickets.ab"
import "internal.ab"' >api.ab
for member in issueTickt issueSecrt issueHiddn; do
    echo "import \"api.ab\" as kit
fun main: int = kit.$member()" >main.ab
    reject --emit-llvm main.ab
    expect 'E_IMPORT_ALIAS_MEMBER_UNKNOWN'
    if [[ $member == issueTickt ]]; then
        expect 'help: Did you mean `kit.issueTicket`?'
        reject --diagnostic-format=legacy --emit-llvm main.ab
    fi
    absent 'Did you mean'
done

echo 'class Ticket<T>(val guest: T)
fun main { val t = Ticket<int>("Ada") }' >main.ab
reject --emit-llvm main.ab
expect 'parameter `guest` of `Ticket<int>` needs an `int`'
expect 'detail: constructor.argument:Ticket<i64>'

export ABLA_PACKAGE_CACHE="$dir/cache" GIT_ALLOW_PROTOCOL=file
mkdir -p kit/src app/src
git -C kit init -q
publish() {
    git -C kit add .
    git -C kit -c user.name=test -c user.email=test@example.invalid commit -qm "$1"
    git -C kit tag "$1"
}
use_tag() {
    local source="gitImportSource(\"kit\", \"file://$dir/kit\", \"tag\", \"$1\")"
    if [[ -n ${2:-} ]]; then source="importSubpath($source, \"$2\")"; fi
    printf 'import %s\nfun main {}\n' "$source" >src/main.ab
}
echo 'name = "app"
entry = "src/main.ab"
version = "1.0.0"' >app/abla.toml
echo 'name = "kit"
entry = "src/lib.ab"
version = "1.0.0"
[exports]' >kit/abla.toml
echo 'fun code(): int = 1' >kit/src/lib.ab
echo 'fun value(): int = 2' >kit/src/extra.ab
publish empty
echo 'extra = "src/extra.ab"
"alternate" = "src/extra.ab"' >>kit/abla.toml
publish exposed
(
    cd app
    use_tag empty extra
    reject package update
    expect "package 'kit' exports nothing"
    for key in extra alternate; do
        use_tag exposed "$key"
        "$compiler" package update
    done
)

echo 'private class Badge(val name: string)
fun makeBadge(name: string): Badge = Badge(name)' >api.ab
echo 'import "api.ab"
fun main { val b: Badge = makeBadge("Ada") }' >main.ab
reject --emit-llvm main.ab
expect 'a private type named `Badge` from another module'
expect 'help: Omit the type annotation'
sed -i 's/b: Badge/b/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null

echo 'export import "not-shipped.ab"' >>kit/src/lib.ab
publish incomplete
(
    cd app
    use_tag incomplete
    reject package update
    expect "package 'kit' (tag 'incomplete') imports \`src/not-shipped.ab\` at src/lib.ab:2:"
    expect "detail: missing provider module '"
    reject --diagnostic-format=legacy package update
    expect "error[E_IMPORT_PROVIDER_MODULE]: missing provider module '"
)

echo 'resource class Roll(var next: int = 1) {
    fun reserve(): int { this.next += 1; this.next }
}
fun main: int {
    val r = Roll()
    val alias = r
    alias.reserve()
}' >main.ab
reject --emit-llvm main.ab
expect '`alias` is borrowed'
expect 'help: Call the method on the owner instead.'
expect '1 total error(s)'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'ownership.borrow-exclusive:Roll.reserve'
expect 'ownership.mutable-borrow:receiver.Roll.reserve'
expect '2 total error(s)'
sed -i '/    alias.reserve()/i\    val bad: int = "wrong"' main.ab
reject --emit-llvm main.ab
expect 'local.initializer:bad'
expect '2 total error(s)'

echo 'fun nextNumber(n: int = "1"): int = n + 1' >kit/src/lib.ab
publish bad-default
reject --emit-llvm kit/src/lib.ab
expect 'The default for parameter `n` of `nextNumber` must be `int`, but is `string`.'
absent 'In package'
(
    cd app
    use_tag bad-default
    "$compiler" package update
    reject build --project . --offline
    expect 'In package `kit`: The default for parameter `n`'
    expect 'detail: function.default:nextNumber'
    reject --diagnostic-format=legacy build --project . --offline
    expect 'error[E_SEMANTIC]: function.default:nextNumber'
)
echo 'library diagnostics passed'
