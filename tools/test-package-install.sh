#!/usr/bin/env bash
# Decision #85: builds use the committed abla.lock. A single-file build (and run, and test) installs the project's
# locked packages itself, at the locked revision, never the selector's head: here the dependency's HEAD moves after
# the lock is written, the package cache is empty and .abla is gone, and the build still gets the locked one, with
# abla.lock untouched. `ablac package install` does the same explicitly; `--offline` with an empty cache refuses.
# Git fetches go to a local repository.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d "$project_root/build/package-install.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
export ABLA_SYSROOT=$project_root ABLA_CACHE_DIR=$project_root/build/.abla-cache
export GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1
fail() { printf 'package install: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }
commit() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c; }

dep=$test_root/dep
mkdir -p "$dep/src"
git -C "$dep" init --quiet --initial-branch=main
printf 'name = "dep"\nversion = "0.1.0"\nentry = "src/dep.ab"\n' > "$dep/abla.toml"
# Only the selected project's own near misses are reported.
printf 'visiblity = "imports"\n' >> "$dep/abla.toml"
echo 'fun depValue(): int = 1' > "$dep/src/dep.ab"
commit "$dep"
locked=$(git -C "$dep" rev-parse HEAD)
touch "$GIT_CONFIG_GLOBAL"
git config --file "$GIT_CONFIG_GLOBAL" url."$dep".insteadOf https://github.com/owner/dep.git

app=$test_root/app
mkdir -p "$app"
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$app/abla.toml"
cat > "$app/main.ab" <<'T'
import github("owner/dep")
fun main: int = depValue() + 41
T
ABLA_PACKAGE_CACHE=$test_root/cache-update "$compiler" package update --project "$app" > "$test_root/update.log" 2>&1 ||
    fail 'update failed' "$test_root/update.log"
if grep -q W_MANIFEST_SPELLING "$test_root/update.log"; then
    fail "reported a spelling warning from a dependency" "$test_root/update.log"
fi
grep -q "revision = \"$locked\"" "$app/abla.lock" || fail 'the lock does not name the first revision' "$app/abla.lock"
cp "$app/abla.lock" "$test_root/lock.before"

# The same refusal has different repairs for a missing source and a digest mismatch.
(
    export ABLA_PACKAGE_CACHE=$test_root/cache-update
    cp -R "$app" "$test_root/bad"
    cd "$test_root/bad"
    sed 's/^digest = .*/digest = "1111111111111111111111111111111111111111"/' abla.lock >bad.lock
    mv bad.lock abla.lock
    for operation in 'package install' 'package vendor' 'build'; do
        # shellcheck disable=SC2086
        if "$compiler" $operation --project . --offline >log 2>&1; then fail "accepted the wrong digest"; fi
        grep -F 'digest mismatch' log || fail "$operation did not identify a mismatch" log
        grep -F 'Restore the reviewed lock or matching content' log || fail "wrong mismatch advice" log
        if grep -F 'package update' log; then fail 'suggested repinning'; fi
    done
    if "$compiler" package install --project . >log 2>&1; then fail 'accepted the wrong digest online'; fi
    grep -F 'E_PACKAGE_DIGEST_MISMATCH' log
    grep -F 'Restore the reviewed lock or matching content' log
    printf 'import gitImportSource("dep", "%s", "tag", "v9.9.9")\nfun main {}\n' "$dep" >main.ab
    if "$compiler" package update --project . >log 2>&1; then fail 'accepted a missing tag'; fi
    grep -F 'leading v' log
    grep -F 'git tag --list' log
    if "$compiler" package add "file://$dep" --tag v1 >log 2>&1; then fail 'accepted local add'; fi
    grep -F 'gitImportSource' log
    grep -F 'ablac package update' log
)

(
    export ABLA_PACKAGE_CACHE=$test_root/cache-update
    cp -R "$app" "$test_root/changes"
    cd "$test_root/changes"
    update() { "$compiler" package update --project . >log; }
    grep -Fx "dep: added -> HEAD (${locked:0:12})" "$test_root/update.log"
    update
    grep -Fx 'No package changes.' log
    git -C "$dep" tag v1
    printf 'import gitImportSource("dep", "%s", "tag", "v1")\nfun main: int = 0\n' "$dep" >main.ab
    update
    grep -F " -> tag v1 (${locked:0:12})" log
    git -C "$dep" tag v2
    sed 's/"v1"/"v2"/' main.ab >tmp
    mv tmp main.ab
    update
    grep -F "dep: tag v1 (${locked:0:12}) -> tag v2 (${locked:0:12})" log
    printf 'fun main: int = 0\n' >main.ab
    update
    grep -F "dep: tag v2 (${locked:0:12}) -> removed" log
)

# The dependency moves on: its head now gives 2, the lock still says 1.
echo 'fun depValue(): int = 2' > "$dep/src/dep.ab"
commit "$dep"

# A fresh checkout: no .abla, an empty cache. A single-file build installs the locked revision.
rm -rf "$app/.abla"
(cd "$app" && ABLA_PACKAGE_CACHE=$test_root/cache-1 "$compiler" build main.ab -o "$test_root/program" --fast) \
    > "$test_root/build.log" 2>&1 || fail 'the single-file build failed' "$test_root/build.log"
set +e; "$test_root/program"; status=$?; set -e
[ "$status" = 42 ] || fail "the build used another revision than the locked one (exit $status, want 42)"
[ "$(cat "$app/.abla/packages/dep/revision")" = "$locked" ] || fail '.abla holds another revision'
cmp -s "$app/abla.lock" "$test_root/lock.before" || fail 'the build changed abla.lock'

# The explicit form.
rm -rf "$app/.abla"
ABLA_PACKAGE_CACHE=$test_root/cache-2 "$compiler" package install --project "$app" > "$test_root/install.log" 2>&1 ||
    fail 'package install failed' "$test_root/install.log"
[ "$(cat "$app/.abla/packages/dep/revision")" = "$locked" ] || fail 'package install installed another revision'
cmp -s "$app/abla.lock" "$test_root/lock.before" || fail 'package install changed abla.lock'

# Offline with nothing cached: refused, by name.
rm -rf "$app/.abla"
if ABLA_PACKAGE_CACHE=$test_root/cache-3 "$compiler" package install --project "$app" --offline > "$test_root/offline.log" 2>&1; then
    fail 'an offline install with an empty cache succeeded' "$test_root/offline.log"
fi
grep -q 'E_PACKAGE_OFFLINE_MISS' "$test_root/offline.log" || fail 'the offline refusal is not E_PACKAGE_OFFLINE_MISS' "$test_root/offline.log"

grep -F 'no usable offline copy' "$test_root/offline.log"
grep -F 'ablac package install' "$test_root/offline.log"
# `--emit-llvm --offline` too: an empty cache is refused by name, with nothing fetched into it; the cache the build
# filled installs the locked revision, offline, in either order of the flag and the file.
rm -rf "$app/.abla"
if (cd "$app" && ABLA_PACKAGE_CACHE=$test_root/cache-4 "$compiler" --emit-llvm main.ab --offline) > /dev/null 2> "$test_root/emit-offline.log"; then
    fail '--emit-llvm --offline with an empty cache succeeded' "$test_root/emit-offline.log"
fi
grep -q 'E_PACKAGE_OFFLINE_MISS' "$test_root/emit-offline.log" ||
    fail 'the --emit-llvm --offline refusal is not E_PACKAGE_OFFLINE_MISS' "$test_root/emit-offline.log"
[ -z "$(ls -A "$test_root/cache-4" 2>/dev/null)" ] || fail '--emit-llvm --offline filled the cache'
for order in 'main.ab --offline' '--offline main.ab'; do
    rm -rf "$app/.abla"
    # shellcheck disable=SC2086
    (cd "$app" && ABLA_PACKAGE_CACHE=$test_root/cache-1 "$compiler" --emit-llvm $order) > "$test_root/emit.ll" 2> "$test_root/emit.log" ||
        fail "--emit-llvm $order with the cache filled failed" "$test_root/emit.log"
    grep -q 'define' "$test_root/emit.ll" || fail "--emit-llvm $order printed no IR" "$test_root/emit.log"
    [ "$(cat "$app/.abla/packages/dep/revision")" = "$locked" ] || fail "--emit-llvm $order installed another revision"
done
# Options may surround a single source. Make the implicit project exit
# differently so ignoring the requested file cannot pass these checks.
(
    mkdir "$test_root/order"
    cd "$test_root/order"
    cp "$app"/{abla.toml,abla.lock,main.ab} .
    sed 's/+ 41/+ 42/' main.ab > other.ab
    export ABLA_PACKAGE_CACHE=$test_root/cache-1
    check_source() {
        local expected=$1 rc=0
        shift
        rm -rf .abla
        rm -f result.ab
        "$compiler" build "$@" > build.log 2>&1 || fail "build $* failed" build.log
        ./result.ab || rc=$?
        [[ $rc == "$expected" ]] || fail "build $* selected the wrong source (exit $rc)"
    }
    check_source 43 --offline other.ab --fast -o result.ab
    check_source 43 --fast other.ab -o result.ab
    check_source 43 -o result.ab --cache-dir objects.ab other.ab --offline --fast
    check_source 43 other.ab --offline --fast -o result.ab
    check_source 42 --offline --cache-dir objects.ab -o result.ab --fast
    check_source 42 --offline --project . -o result.ab --fast
    cmp abla.lock "$test_root/lock.before" || fail 'reordered build changed the lock'
)

# Project and dependency diagnostics stand alone. Invalid options still
# get usage, including when a target error follows a project error.
(
    mkdir "$test_root/diagnostics"
    cd "$test_root/diagnostics"
    export ABLA_PACKAGE_CACHE=$test_root/empty
    build_error() {
        local expected=$1 usage=$2 rc=0
        shift 2
        "$compiler" build "$@" > build.log 2>&1 || rc=$?
        # A mistake in the command line is exit 2, a failed build 1.
        [[ $rc == "${misuse:-$((usage + 1))}" ]] && grep -Fq "$expected" build.log || fail "build $* expected $expected" build.log
        [[ $(grep -c '^usage:' build.log || true) == "$usage" ]] || fail "build $* unexpected usage count" build.log
    }
    build_error 'missing package manifest' 0
    build_error 'missing package manifest' 0 --project .
    build_error 'unsupported target' 1 --project . --target nowhere
    grep -q 'missing package manifest' build.log || fail 'missing project error before target error' build.log
    build_error 'a raw target requires' 1 --project . --target x86_64-linux --target-triple x86_64-unknown-linux-gnu --object-format elf
    grep -q 'missing package manifest' build.log || fail 'missing project error before raw target conflict' build.log
    build_error 'usage:' 1 --project . --unknown
    printf 'name = "bad name"\n' > abla.toml
    build_error 'invalid package name' 0 --project .
    cp "$app/abla.toml" .
    build_error 'package entry does not exist' 0 --project .
    printf 'import gitImportSource("dep", "/some path", "branch", "main")\nfun main: int = 0\n' > main.ab
    build_error E_IMPORT_PROVIDER_DESCRIPTOR 0 --project .
    cp "$app/main.ab" .
    build_error E_PACKAGE_LOCK_MISSING 0 --project . --offline
    cp "$app/abla.lock" .
    build_error E_PACKAGE_OFFLINE_MISS 0 --project . --offline
    build_error E_PACKAGE_OFFLINE_MISS 0 main.ab --offline
    build_error E_PACKAGE_OFFLINE_MISS 0 --offline main.ab
    build_error 'usage:' 1 --offline main.ab other.ab
    build_error 'usage:' 1 --offline --project . main.ab
    build_error 'usage:' 1 main.ab --offline --project .
    build_error 'usage:' 1 --project "" main.ab --offline
    build_error 'usage:' 1 --offline -- main.ab
    misuse=2 build_error 'already optimized' 0 --release main.ab --offline
    misuse=2 build_error 'already optimized' 0 main.ab --release --offline
    build_error 'usage:' 1 --no-such-option main.ab --offline
    build_error 'usage:' 1 main.ab --no-such-option --offline
    [[ ! -d $ABLA_PACKAGE_CACHE/git ]] || fail 'offline build filled the cache'
    echo malformed > abla.lock
    build_error E_PACKAGE_MANIFEST 0 main.ab --offline
)

# Run options stop at the first --. Use distinct program exits for the
# locked value and each exact argument list, both in process and built.
cat > "$app/main.ab" <<'T'
import github("owner/dep")
import "abla/process/arguments"
fun main: int {
    if (processArgumentCount() == 0) return depValue() + 41
    if (processArgumentCount() == 1 && processArgument(0) == "--offline") return 43
    if (processArgumentCount() == 3 && processArgument(0) == "--offline" &&
        processArgument(1) == "--" && processArgument(2) == "--built") return 44
    99
}
T
run_case() {
    local cache=$1 expected=$2 rc=0 log=$test_root/run.log
    shift 2
    if [ "$mode" = built ]; then set -- --built "$@"; fi
    rm -rf "$app/.abla"
    (cd "$app" && ABLA_PACKAGE_CACHE="$test_root/$cache" "$compiler" run "$@") > "$log" 2>&1 || rc=$?
    if [ "$expected" = miss ]; then
        [ "$rc" = 1 ] && grep -q E_PACKAGE_OFFLINE_MISS "$log" || fail "run $* did not report an offline miss" "$log"
        if grep -q '^usage:' "$log"; then fail "run $* added usage after an offline miss" "$log"; fi
        [ -z "$(ls -A "$test_root/$cache" 2>/dev/null)" ] || fail "run $* filled an offline cache"
    else
        [ "$rc" = "$expected" ] || fail "run $* returned $rc, expected $expected" "$log"
    fi
}
for mode in default built; do
    for cache in empty cache-1; do
        expected=miss
        if [ "$cache" = cache-1 ]; then expected=42; fi
        run_case "$cache" "$expected" main.ab --offline
        run_case "$cache" "$expected" --offline main.ab
        run_case "$cache" "$expected" --offline
        run_case "$cache" "$expected" --offline --project .
        run_case "$cache" "$expected" --project . --offline
    done
    run_case cache-1 43 main.ab --offline -- --offline
    run_case "tail-$mode" 43 main.ab -- --offline
    run_case "operand-$mode" 44 --cache-dir --offline main.ab -- --offline -- --built
done
cmp -s "$app/abla.lock" "$test_root/lock.before" || fail 'run changed abla.lock'
echo "package install: build, install, emit and run respect the lock and offline mode, program arguments pass through"
