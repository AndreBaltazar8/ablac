#!/usr/bin/env bash
# `package update` reads a dependency's modules to find its import providers, and the build reads its prepared copy's the same way to check
# them against the lock. That pass may read, like the build itself (tools/test-package-symlink.sh), only files of the dependency: an import
# by an absolute or a ../ path, or through a symbolic link, out of the package (its entry included) would read a file of the developer's
# machine there and take that file's import providers for the dependency's own (here `owner/planted` ended up in the lock). Each, and an
# import of a FIFO outside, is refused naming the import, before anything is locked; a path and a link that stay inside still work.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d "$project_root/build/package-update-containment.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
export ABLA_SYSROOT=$project_root ABLA_CACHE_DIR=$project_root/build/.abla-cache
export GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1
touch "$GIT_CONFIG_GLOBAL"
git config --file "$GIT_CONFIG_GLOBAL" url."$test_root/dep".insteadOf https://github.com/owner/dep.git
git config --file "$GIT_CONFIG_GLOBAL" url."$test_root/planted".insteadOf https://github.com/owner/planted.git
fail() { printf 'package update containment: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }
commit_in() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c; }

# A package no dependency names: only a file outside the dependency does.
mkdir -p "$test_root/planted"
git -C "$test_root/planted" init --quiet --initial-branch=main
printf 'name = "planted"\nversion = "0.1.0"\nentry = "planted.ab"\n' > "$test_root/planted/abla.toml"
echo 'fun plantedValue(): int = 5' > "$test_root/planted/planted.ab"
commit_in "$test_root/planted"
# The file outside: an ordinary module of the machine that happens to import a provider.
printf 'import github("owner/planted")\nfun outsideValue(): int = 1\n' > "$test_root/outside.ab"
mkfifo "$test_root/fifo.ab"

dep=$test_root/dep
app=$test_root/app
mkdir -p "$app"
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$app/abla.toml"
printf 'import github("owner/dep")\nfun main: int = depValue()\n' > "$app/main.ab"

new_dep() { # the import line of dep.ab
    rm -rf "$dep" "$app/abla.lock" "$app/.abla"
    mkdir -p "$dep/sub"
    git -C "$dep" init --quiet --initial-branch=main
    printf 'name = "dep"\nversion = "0.1.0"\nentry = "dep.ab"\n' > "$dep/abla.toml"
    printf '%s\nfun depValue(): int = 7\n' "$1" > "$dep/dep.ab"
    echo 'fun real(): int = 7' > "$dep/real.ab"
    : > "$dep/sub/keep"
}
# update NAME: exit status of `package update` (124 when it had to be stopped), its output in NAME.log.
update() {
    local status=0
    ABLA_PACKAGE_CACHE=$test_root/cache-$1 timeout 60 "$compiler" package update --project "$app" > "$test_root/$1.log" 2>&1 || status=$?
    echo "$status"
}
refused() { # NAME WHAT: update must fail at once, lock nothing, and name the import
    local status
    status=$(update "$1")
    [ "$status" != 124 ] || fail "$2: package update did not finish within 60 s" "$test_root/$1.log"
    [ "$status" != 0 ] || fail "$2: package update accepted it$(grep -q planted "$app/abla.lock" 2>/dev/null && echo ', and locked owner/planted from the file outside')" "$test_root/$1.log"
    [ ! -e "$app/abla.lock" ] || fail "$2: a lock was written" "$test_root/$1.log"
    grep -q "E_PACKAGE_IMPORT_OUTSIDE" "$test_root/$1.log" || fail "$2: no E_PACKAGE_IMPORT_OUTSIDE diagnostic" "$test_root/$1.log"
}

# The cache holds the checkout five levels below the test root, so these relative paths reach the test root's files there.
for case in "absolute|$test_root/outside.ab" "up|../../../../../outside.ab" "dot|sub/../../../../../../outside.ab"; do
    IFS='|' read -r name target <<< "$case"
    new_dep "import \"$target\""
    commit_in "$dep"
    refused "path-$name" "an import \"$target\" out of the package"
done
new_dep 'import "leak.ab"'
ln -s "$test_root/outside.ab" "$dep/leak.ab"
commit_in "$dep"
refused link "an import through a link out of the package"
new_dep "import \"$test_root/fifo.ab\""
commit_in "$dep"
refused fifo "an import of a FIFO outside the package"
# The entry itself a link out of the package.
new_dep ''
rm "$dep/dep.ab"
ln -s "$test_root/outside.ab" "$dep/dep.ab"
commit_in "$dep"
refused entry "an entry that is a link out of the package"

# Inside the package: a ../ path that stays in, and a link to its own file, both still lock and build.
new_dep 'import "sub/../real.ab"'
echo 'fun other(): int = 0' > "$dep/other.ab"
ln -s other.ab "$dep/alias.ab"
printf 'import "sub/../real.ab"\nimport "alias.ab"\nfun depValue(): int = real() + other()\n' > "$dep/dep.ab"
commit_in "$dep"
[ "$(update inside)" = 0 ] || fail 'a path and a link that stay inside the package were refused' "$test_root/inside.log"
grep -q 'name = "dep"' "$app/abla.lock" || fail 'the inside package was not locked' "$test_root/inside.log"
status=0
(cd "$app" && ABLA_PACKAGE_CACHE=$test_root/cache-inside "$compiler" run main.ab > "$test_root/run-inside.log" 2>&1) || status=$?
[ "$status" = 7 ] || fail "the inside package does not build and run 7 (got $status)" "$test_root/run-inside.log"

# A package update refuses can still meet a project build through a lock written by hand (here from the inside case's lock,
# with the commit's revision and tree): the build's own check of the lock reads the prepared copy's modules the same way.
cp "$app/abla.lock" "$test_root/template.lock"
hand_lock() {
    sed -e "s/^revision = .*/revision = \"$(git -C "$dep" rev-parse HEAD)\"/" \
        -e "s/^digest = .*/digest = \"$(git -C "$dep" rev-parse 'HEAD^{tree}')\"/" "$test_root/template.lock" > "$app/abla.lock"
}
project() { # NAME: exit status of a project build, its output in project-NAME.log
    local status=0
    (cd "$app" && ABLA_PACKAGE_CACHE=$test_root/cache-$1 timeout 60 "$compiler" build --project . -o "$test_root/project-$1" > "$test_root/project-$1.log" 2>&1) || status=$?
    echo "$status"
}

# A subpath (github("owner/dep/sub"), sub.ab beside the entry) whose module imports a file outside: refused by update, and by a
# project build's check of a lock written by hand.
new_dep ''
printf 'import "%s"\nfun subValue(): int = 3\n' "$test_root/outside.ab" > "$dep/sub.ab"
commit_in "$dep"
printf 'import github("owner/dep/sub")\nfun main: int = subValue()\n' > "$app/main.ab"
refused subpath "a subpath module's import out of the package"
hand_lock
[ "$(project subpath)" != 0 ] || fail 'a project build of a subpath that imports out of its package built' "$test_root/project-subpath.log"
grep -q "E_PACKAGE_IMPORT_OUTSIDE" "$test_root/project-subpath.log" || fail "the project build's lock check did not refuse the subpath's import" "$test_root/project-subpath.log"
printf 'import github("owner/dep")\nfun main: int = depValue()\n' > "$app/main.ab"

# An absolute path into the prepared copy through a link and back out (`<copy>/sub2/../outside.ab`, sub2 -> a directory outside):
# judged as written it is `<copy>/outside.ab`, inside, while the file system follows sub2 and reads the test root's outside.ab. The
# path read must be the path judged: the file outside (which imports owner/planted) is never read.
mkdir -p "$test_root/outdir"
new_dep "import \"$app/.abla/packages/dep/source/sub2/../outside.ab\""
ln -s "$test_root/outdir" "$dep/sub2"
commit_in "$dep"
refused normalized "an absolute import through a link and back out"
hand_lock
[ "$(project normalized)" != 0 ] || fail 'a project build of an import through a link and back out built' "$test_root/project-normalized.log"
! grep -q planted "$test_root/project-normalized.log" ||
    fail "the project build read the file outside through sub2/.. (its provider owner/planted was seen)" "$test_root/project-normalized.log"

echo "package update containment: a dependency's import out of its package (absolute, ../, a link, its entry, a FIFO, a subpath's module) is refused by package update and a project build's lock check, naming it; a path is read as it is judged; paths inside still work"
