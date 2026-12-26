#!/usr/bin/env bash
# A library, its tests and a caller using the public entry.
set -euo pipefail
cc=${1:-build/ablac}
[[ $cc == /* ]] || cc=$PWD/$cc
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/author.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
refuse() {
    local want=$1 status=0
    shift
    "$cc" "$@" >log 2>&1 || status=$?
    [[ $status == "$want" ]] || { cat log; echo "expected exit $want, got $status"; exit 1; }
}
has() { grep -F -- "$1" log >/dev/null || { cat log; echo "missing $1"; exit 1; }; }
lacks() { if grep -F -- "$1" log >/dev/null; then cat log; exit 1; fi; }

mkdir -p kit/src kit/tests
(
    cd kit
    printf 'name = "kit"\nentry = "src/index.ab"\n' >abla.toml
    echo 'fun boxes(n: int): int = n' >src/math.ab
    echo 'import "math.ab"' >src/index.ab
    echo 'import "../src/index.ab"
fun main: int = boxes(0)' >tests/check.test.ab
    refuse 1 --emit-llvm tests/check.test.ab
    has 'use `export import` in src/index.ab'
    has 'help: add: import "../src/math.ab"'
    echo 'export import "math.ab"' >src/index.ab
    "$cc" --emit-llvm tests/check.test.ab >/dev/null
    echo 'import "math.ab"' >src/other.ab
    sed 's/index/other/' tests/check.test.ab >other
    mv other tests/check.test.ab
    refuse 1 --emit-llvm tests/check.test.ab
    lacks 'use `export import`'
)

mkdir no-lock
(
    cd no-lock
    printf 'name = "app"\nentry = "main.ab"\n' >abla.toml
    echo 'version = 2' >abla.lock
    echo 'import gitImportSource("kit", "file:///missing", "tag", "v1") as pack
fun main { pack.boxes(items = 2) }' >main.ab
    refuse 1 --emit-llvm main.ab
    has E_PACKAGE_IMPORT
    lacks E_NAMED_ARGUMENT_TARGET
    echo 'class Shop { fun price(n: int): int = n }
fun other: int = Shop().price(bad = 0)' >>main.ab
    refuse 1 --emit-llvm main.ab
    has E_PACKAGE_IMPORT
    has 'named call `price`'
)
mkdir caller
cd caller
echo 'fun boxes(n: int): int = n
private fun hidden(n: int): int = n' >lib.ab
rejectCall() {
    printf '%s\nfun main: int = %s\n' "$1" "$2" >main.ab
    refuse 1 --emit-llvm main.ab
}
for callee in p.boxs p.hidden boxes; do
    rejectCall 'import "lib.ab" as p' "$callee(n = 0)"
    lacks E_NAMED_ARGUMENT_TARGET
    has '1 total error'
done
rejectCall 'import "lib.ab"' 'hidden(n = 0)'
has 'private'
has '1 total error'
rejectCall 'class Shop { fun price(n: int): int = n }' 'Shop().price(bad = 0)'
has E_NAMED_ARGUMENT_TARGET

rejectCall 'fun pack(items: int, capacity: int): int = items' 'pack(capcity = 1)'
has 'did you mean `capacity`'
has 'required parameter `items`'
lacks 'required parameter `capacity`'
has '2 total error'
rejectCall 'fun pack(header: int, heater: int): int = 0' 'pack(heaxer = 1)'
has '3 total error'

echo 'export import "lib.ab"' >entry.ab
rejectCall 'import "entry.ab" as p' 'boxes(0)'
has 'Use `p.boxes`'
# Reuse an alias index in the same file. Keep an independent signature
# failure between two unresolved calls, including its position.
cp main.ab single
cat >main.ab <<'AB'
import "entry.ab" as p
class Shop { fun price(n: int): int = n }
fun main {
    boxes(n = 0)
    Shop().price(bad = 0)
    boxes(n = 1)
}
AB
refuse 1 --emit-llvm main.ab
has '3 total error'
has 'named call `price`'
has 'main.ab:5:5'
[[ $(grep -c '^error\[E_NAMED_ARGUMENT_TARGET\]' log) == 1 ]]
has 'Use `p.boxes`'
sed 's/boxes/p.boxes/' single >qualified
mv qualified main.ab
"$cc" --emit-llvm main.ab >/dev/null
rejectCall 'import "lib.ab" as p' 'hidden(0)'
lacks 'Use `p.hidden`'
echo 'import "lib.ab"' >entry.ab
rejectCall 'import "entry.ab" as p' 'boxes(0)'
lacks 'Use `p.boxes`'
echo 'fun boxes(n: int): int = n' >second.ab
rejectCall 'import "lib.ab" as p
import "second.ab" as other' 'boxes(0)'
lacks 'through the import alias'
cd ..

mkdir app
cd app
echo 'name = "app"
entry = "main.ab"' >abla.toml
echo 'fun main {}' >main.ab
refuse 0 package install --offline
has 'No abla.lock to install.'
cp abla.toml bare
echo '[dependencies]
kit = { git = "file:///missing", tag = "v1" }' >>abla.toml
refuse 2 package install --offline
has E_PACKAGE_LOCK_MISSING
[[ ! -e abla.lock ]]
mv bare abla.toml

export GIT_CONFIG_GLOBAL=$dir/gitconfig GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file ABLA_PACKAGE_CACHE=$dir/cache
(
    mkdir "$dir/empty"
    cd "$dir/empty"
    echo 'import github("fixture/misspelled")
fun main {}' >main.ab
    refuse 1 build main.ab
    has 'name = "app"'
    has 'entry = "main.ab"'
    has 'ablac package update'
    lacks 'locked package'
    refuse 2 package update
    has 'entry = "main.ab"'
    lacks 'usage:'
    echo 'entry = "main.ab"' >abla.toml
    refuse 1 build main.ab
    has 'ablac package update'
    lacks 'locked package'
    git config --file "$GIT_CONFIG_GLOBAL" url."file://$dir/absent/".insteadOf https://github.com/fixture/
    refuse 1 package update
    has "dependency 'misspelled'"
    has 'repository spelling'
    [[ ! -e abla.lock ]]
)
git -C ../kit init -q
git -C ../kit add src abla.toml
git -C ../kit -c user.name=test -c user.email=test@example.invalid commit -qm kit
git -C ../kit tag v1
provider() { printf 'gitImportSource("%s", "file://%s/kit", "tag", "v1")' "$1" "$dir"; }
echo "import $(provider parcel)
fun main {}" >main.ab
refuse 1 package update
has "dependency 'parcel'"
has "declares the name 'kit'"
has '`as parcel`'
echo "import $(provider kit) as parcel
fun main: int = parcel.boxes(0)" >main.ab
"$cc" package update
"$cc" --emit-llvm --offline main.ab >/dev/null
cp main.ab qualified
rejectCall "import $(provider kit) as parcel" 'boxes(n = 0)'
has 'Use `parcel.boxes`'
has '1 total error'
mv qualified main.ab

"$cc" package vendor --offline
stale=1111111111111111111111111111111111111111
printf %s "$stale" >vendor/kit/.abla-revision
mv .abla saved-prepared
mv "$dir/cache" "$dir/saved-cache"
refuse 1 package install --offline
has E_PACKAGE_OFFLINE_MISS
has 'vendor/kit'
has "$stale"
has "$(git -C ../kit rev-parse HEAD)"
has 'Restore the vendor tree for the reviewed lock'
lacks 'package update'
mv vendor old-vendor
mv "$dir/saved-cache" "$dir/cache"

echo "import importSubpath($(provider kit), \"src/math.ab\") as p
fun main: int = p.boxes(0)" >main.ab
refuse 1 package update
has E_PACKAGE_SUBPATH_MISSING
has 'Use "math"'
sed 's,src/math.ab,math,' main.ab >fixed
mv fixed main.ab
"$cc" package update
"$cc" --emit-llvm --offline main.ab >/dev/null

mv main.ab missing.ab
refuse 2 package update
has 'package entry does not exist'
has 'help: set `entry`'
lacks 'usage:'
