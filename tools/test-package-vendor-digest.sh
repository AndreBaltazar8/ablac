#!/usr/bin/env bash
# A vendored dependency (vendor/<name>, from `ablac package vendor`) is trusted only if its files hash to the digest
# abla.lock records: its two marker files say which revision it claims to be, not that the files are that revision.
# Here a vendored copy is edited (a changed file, then an added file) with its markers and the lock untouched, and
# the build refuses it naming the package; the untouched copy still builds. The dependency is a local repository.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d "$project_root/build/package-vendor.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
export ABLA_SYSROOT=$project_root ABLA_CACHE_DIR=$project_root/build/.abla-cache
export GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1
touch "$GIT_CONFIG_GLOBAL"
git config --file "$GIT_CONFIG_GLOBAL" url."$test_root/dep".insteadOf https://github.com/owner/dep.git
fail() { printf 'package vendor digest: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }

dep=$test_root/dep
mkdir -p "$dep"
git -C "$dep" init --quiet --initial-branch=main
printf 'name = "dep"\nversion = "0.1.0"\nentry = "dep.ab"\n' > "$dep/abla.toml"
echo 'fun depValue(): int = 7' > "$dep/dep.ab"
git -C "$dep" add -A && git -C "$dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c

app=$test_root/app
mkdir -p "$app"
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$app/abla.toml"
printf 'import github("owner/dep")\nfun main: int = depValue()\n' > "$app/main.ab"
export ABLA_PACKAGE_CACHE=$test_root/cache
"$compiler" package update --project "$app" > "$test_root/update.log" 2>&1 || fail 'update failed' "$test_root/update.log"
"$compiler" package vendor --project "$app" > "$test_root/vendor.log" 2>&1 || fail 'vendor failed' "$test_root/vendor.log"
[ -f "$app/vendor/dep/.abla-digest" ] || fail 'no vendored copy'
cp -R "$app/vendor" "$test_root/single"
cp "$app/abla.lock" "$test_root/locked"
check_help() {
    grep -Fq "help: Move 'vendor/dep' outside vendor/ to save local changes. Restore the entire directory from a copy matching abla.lock, or run 'ablac package vendor --offline' from the project root if all missing packages are cached." "$1" ||
        fail 'missing recovery instructions' "$1"
}

build() { (cd "$app" && rm -rf .abla && ABLA_PACKAGE_CACHE=$test_root/cache-$1 "$compiler" run main.ab > "$test_root/$1.log" 2>&1; echo $?); }
[ "$(build clean)" = 7 ] || fail 'the untouched vendored copy no longer builds' "$test_root/clean.log"

echo 'fun depValue(): int = 99' > "$app/vendor/dep/dep.ab"
changed_status=$(build changed)
[ "$changed_status" != 99 ] && [ "$changed_status" != 7 ] || fail 'a vendored file with another content was used' "$test_root/changed.log"
grep -q "E_PACKAGE_VENDOR_DIGEST_MISMATCH.*'dep'" "$test_root/changed.log" || fail 'no mismatch diagnostic naming the package for a changed file' "$test_root/changed.log"
check_help "$test_root/changed.log"

# With a warm cache, save the edited copy and regenerate from the lock.
mv "$app/vendor/dep" "$test_root/saved-edit"
rm -rf "$app/.abla"
(cd "$app" && "$compiler" package vendor --offline) > "$test_root/recover.log" 2>&1 ||
    fail 'cached recovery failed' "$test_root/recover.log"
diff -r "$test_root/single" "$app/vendor" || fail 'cached recovery changed the package'
cmp "$test_root/locked" "$app/abla.lock" || fail 'cached recovery changed the lock'
grep -q '= 99' "$test_root/saved-edit/dep.ab" || fail 'lost the saved edit'
echo 'fun extra(): int = 1' > "$app/vendor/dep/extra.ab"
[ "$(build added)" != 7 ] || fail 'a vendored copy with an added file was used' "$test_root/added.log"
grep -q "E_PACKAGE_VENDOR_DIGEST_MISMATCH.*'dep'" "$test_root/added.log" || fail 'no mismatch diagnostic for an added file' "$test_root/added.log"

check_help "$test_root/added.log"
# A clean directory also removes untracked additions, even with no cache.
mv "$app/vendor/dep" "$test_root/saved-addition"
cp -R "$test_root/single/dep" "$app/vendor/"
rm -rf "$app/.abla"
ABLA_PACKAGE_CACHE=$test_root/cold "$compiler" build --project "$app" --fast --offline --no-cache -o "$test_root/out" > "$test_root/cold.log" 2>&1 ||
    fail 'cold offline recovery failed' "$test_root/cold.log"
[ "$(build restored)" = 7 ] || fail 'the restored vendored copy no longer builds' "$test_root/restored.log"
cmp "$test_root/locked" "$app/abla.lock" || fail 'cold recovery changed the lock'
test -f "$test_root/saved-addition/extra.ab" || fail 'lost the saved addition'

# A fresh checkout can republish from vendor alone. Rebuild the graph
# even then, since it may contain a dependency no longer in the lock.
offline_vendor() {
    rm -rf "$app/.abla"
    ABLA_PACKAGE_CACHE=$1 "$compiler" package vendor --offline --project "$app" > "$test_root/replay.log" 2>&1
}
refuse_vendor() {
    cp -R "$app/vendor" "$test_root/before"
    cp "$app/abla.lock" "$test_root/before.lock"
    if offline_vendor "$1"; then fail "expected $2"; fi
    grep -q "$2" "$test_root/replay.log" || fail "expected $2" "$test_root/replay.log"
    diff -r "$test_root/before" "$app/vendor" || fail 'failed refresh changed vendor'
    cmp "$test_root/before.lock" "$app/abla.lock" || fail 'failed refresh changed the lock'
    rm -rf "$test_root/before"
}
mkdir "$app/vendor/obsolete"
offline_vendor "$test_root/empty" || fail 'offline refresh needed a cache' "$test_root/replay.log"
diff -r "$test_root/single" "$app/vendor" || fail 'refresh did not keep exactly the locked package'
# Simulate a change during the copy, after preparation checked the original.
mkdir "$test_root/bin"
export VENDOR_TEST_CP=$(command -v cp)
cat > "$test_root/bin/cp" <<'EOF'
#!/usr/bin/env bash
set -eu
"$VENDOR_TEST_CP" "$@"
case "${!#}" in
    */vendor.tmp.*/dep) echo 'fun extra(): int = 1' > "${!#}/extra.ab" ;;
esac
EOF
chmod +x "$test_root/bin/cp"
PATH="$test_root/bin:$PATH" refuse_vendor "$test_root/empty" "E_PACKAGE_VENDOR_DIGEST_MISMATCH.*'dep'"
echo 'fun depValue(): int = 99' > "$app/vendor/dep/dep.ab"
refuse_vendor "$test_root/cache" "E_PACKAGE_VENDOR_DIGEST_MISMATCH.*'dep'"
check_help "$test_root/replay.log"
echo stale > "$app/vendor/dep/.abla-revision"
offline_vendor "$test_root/cache" || fail 'stale revision was not replaced' "$test_root/replay.log"
diff -r "$test_root/single" "$app/vendor" || fail 'replacement differs from the original'

# Add a second dependency. Keep the first only in vendor and the second
# only in cache, then replay with no cache once both have been vendored.
other=$test_root/other
git init -q --initial-branch=main "$other"
printf 'name = "other"\nentry = "other.ab"\n' > "$other/abla.toml"
echo 'fun otherValue(): int = 5' > "$other/other.ab"
git -C "$other" add -- abla.toml other.ab
git -C "$other" -c user.name=t -c user.email=t@example.invalid commit -qm other
git config --file "$GIT_CONFIG_GLOBAL" url."$other".insteadOf https://github.com/owner/other.git
printf 'import github("owner/dep")\nimport github("owner/other")\nfun main: int = depValue() + otherValue()\n' > "$app/main.ab"
"$compiler" package update --project "$app" > "$test_root/update.log" 2>&1 || fail 'two-package update failed' "$test_root/update.log"
refuse_vendor "$test_root/empty" "E_PACKAGE_OFFLINE_MISS.*'other'"
rm -rf "$test_root/cache/git/dep"
offline_vendor "$test_root/cache" || fail 'mixed refresh failed' "$test_root/replay.log"
diff -r "$test_root/single/dep" "$app/vendor/dep" || fail 'mixed refresh changed the first package'
cmp "$other/other.ab" "$app/vendor/other/other.ab" || fail 'mixed refresh omitted the second package'
offline_vendor "$test_root/empty" || fail 'two-package refresh failed' "$test_root/replay.log"
[ "$(build mixed)" = 12 ] || fail 'refreshed graph did not build' "$test_root/mixed.log"

# With no dependency left, vendor succeeds and drops the copies of the ones there were.
printf 'fun main: int = 3\n' > "$app/main.ab"
"$compiler" package update --project "$app" > "$test_root/update.log" 2>&1 || fail 'update to no packages failed' "$test_root/update.log"
"$compiler" package vendor --project "$app" > "$test_root/vendor.log" 2>&1 || fail 'vendor with no packages failed' "$test_root/vendor.log"
[ ! -e "$app/vendor/dep" ] && [ ! -e "$app/vendor/other" ] || fail 'vendor kept a package the project no longer has'

echo "package vendor digest: changed files are refused and offline refresh preserves matching packages in full and mixed graphs"
