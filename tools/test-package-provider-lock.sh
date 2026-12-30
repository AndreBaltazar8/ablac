#!/usr/bin/env bash
# A package import reads a prepared copy (.abla/packages/<name>) only as the lock describes it, on every route. The locked
# install and its hash check run before `--emit-llvm` and `serve` as before `build`, `run` and `test`: a copy whose files were
# changed under its markers is prepared again from the cache, not read. And the loader takes a copy only when the lock beside
# it has the package's row and the copy's markers (revision, digest, source) are that row's: a copy with no lock row is not
# the package. (The editor's analysis checked this already; tools/test-package-update-containment.sh covers what a copy may import.)
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
test_root=$(mktemp -d "$project_root/build/package-provider-lock.XXXXXX")
server=""
cleanup() {
    [[ -z $server ]] || { kill -TERM -- "-$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; }
    rm -rf -- "$test_root"
}
trap cleanup EXIT
export ABLA_SYSROOT=$project_root ABLA_CACHE_DIR=$project_root/build/.abla-cache ABLA_PACKAGE_CACHE=$test_root/cache
export GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1
touch "$GIT_CONFIG_GLOBAL"
git config --file "$GIT_CONFIG_GLOBAL" url."$test_root/dep".insteadOf https://github.com/owner/dep.git
fail() { printf 'package provider lock: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }

dep=$test_root/dep
app=$test_root/app
mkdir -p "$dep" "$app"
git -C "$dep" init --quiet --initial-branch=main
printf 'name = "dep"\nversion = "0.1.0"\nentry = "dep.ab"\n' > "$dep/abla.toml"
printf 'fun depValue(): int = 7\n' > "$dep/dep.ab"
git -C "$dep" add -A && git -C "$dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n' > "$app/abla.toml"
printf 'import "abla/io"\nimport github("owner/dep")\nfun main { println("dep=${depValue()}") }\n' > "$app/main.ab"
timeout 60 "$compiler" package update --project "$app" > "$test_root/update.log" 2>&1 || fail 'package update failed' "$test_root/update.log"
(cd "$app" && timeout 120 "$compiler" run --cache-dir "$test_root/cache-run" main.ab > "$test_root/run.log" 2>&1) || fail 'the app does not run' "$test_root/run.log"
grep -q '^dep=7$' "$test_root/run.log" || fail 'the app does not print dep=7' "$test_root/run.log"
copy=$app/.abla/packages/dep/source/dep.ab
[[ -f $copy ]] || fail "no prepared copy at $copy"
# tamper: the copy's file changed under its markers (a restored cache, a commit of .abla, a write at compile time).
tamper() { chmod u+w "$copy"; printf 'fun depValue(): int = 9\n' > "$copy"; }
restored() { grep -q 'depValue(): int = 7' "$copy"; }

# --emit-llvm installs first: the changed copy is prepared again before anything reads it.
tamper
(cd "$app" && timeout 120 "$compiler" --emit-llvm main.ab > "$test_root/emit.ll" 2> "$test_root/emit.log") || fail '--emit-llvm failed' "$test_root/emit.log"
restored || fail '--emit-llvm read a prepared copy whose files were changed (it was not installed again first)' "$test_root/emit.log"

# serve installs first too: its first build runs the locked package.
tamper
set -m
(cd "$app" && exec env ABLA_MAX_SECONDS=150 "$compiler" serve main.ab > "$test_root/serve.out" 2> "$test_root/serve.err" </dev/null) &
server=$!
set +m
attempt=0
while ! grep -q '^dep=' "$test_root/serve.out" 2>/dev/null; do
    attempt=$((attempt + 1))
    [[ $attempt -lt 1200 ]] || fail 'serve printed no dep= line within 120 s' "$test_root/serve.err"
    kill -0 "$server" 2>/dev/null || fail 'serve ended before printing a dep= line' "$test_root/serve.err"
    sleep 0.1
done
grep -q '^dep=7$' "$test_root/serve.out" || fail "serve ran a prepared copy whose files were changed ($(grep '^dep=' "$test_root/serve.out"))" "$test_root/serve.err"
kill -TERM -- "-$server" 2>/dev/null || true
wait "$server" 2>/dev/null || true
server=""

# No lock row: the prepared copy alone is not the package (the loader looked the name up and took the copy). Each `run` has a cache
# directory of its own: this one would otherwise start the program the first `run` cached, which is the locked package as built then
# (docs/packages.md), without loading it again.
mv "$app/abla.lock" "$test_root/abla.lock.saved"
status=0
(cd "$app" && timeout 120 "$compiler" run --cache-dir "$test_root/cache-nolock" main.ab > "$test_root/nolock.log" 2>&1) || status=$?
! grep -q '^dep=' "$test_root/nolock.log" || fail 'a prepared copy with no lock row was run as the package' "$test_root/nolock.log"
[[ $status != 0 ]] || fail 'a build with a prepared copy and no lock row succeeded' "$test_root/nolock.log"
mv "$test_root/abla.lock.saved" "$app/abla.lock"
(cd "$app" && timeout 120 "$compiler" run --cache-dir "$test_root/cache-again" main.ab > "$test_root/again.log" 2>&1) || fail 'the app does not run again with its lock' "$test_root/again.log"
grep -q '^dep=7$' "$test_root/again.log" || fail 'the app does not print dep=7 again' "$test_root/again.log"
echo "package provider lock: --emit-llvm and serve install the locked packages first, and a prepared copy with no lock row is not read"

# A selector can change without the commit changing. Explain both selectors.
git -C "$dep" tag v1
app_selector="$test_root/selector"
mkdir -p "$app_selector"
cp "$app/abla.toml" "$app_selector/"
(
    cd "$app_selector"
    printf 'import gitImportSource("dep", "file://%s", "tag", "v1")\nfun main: int = depValue() - 7\n' "$dep" >main.ab
    printf 'version = 2\n' >abla.lock
    if "$compiler" run --fast --offline --project . >log 2>&1; then fail 'absent selector ran'; fi
    grep -Fq "selector 'v1' is absent from abla.lock" log || fail 'missing selector diagnostic' log
    grep -Fq 'run `ablac package update` and review abla.lock' log || fail 'missing lock repair' log
    "$compiler" package update
    sed 's/"tag", "v1"/"branch", "main"/' main.ab >changed.ab
    mv changed.ab main.ab
    for target in --project file; do
        if [[ $target == --project ]]; then set -- --project .; else set -- main.ab; fi
        if "$compiler" run --fast --offline "$@" >log 2>&1; then fail 'stale selector ran'; fi
        grep -Fq 'E_PACKAGE_LOCK_DISAGREEMENT' log || fail "missing diagnostic detail" log
        grep -Fq "branch 'main'" log || fail "missing diagnostic detail" log
        grep -Fq "tag 'v1'" log || fail "missing diagnostic detail" log
        grep -Fq 'ablac package update' log || fail "missing diagnostic detail" log
    done
    "$compiler" package update
    "$compiler" run --fast --offline --project .
)

# A test is outside the entry's graph. Its Git provider needs a manifest
# declaration even after a successful update of the empty application.
only="$test_root/only"
mkdir -p "$only/tests"
cp "$app/abla.toml" "$only/"
(
    cd "$only"
    echo 'fun main {}' >main.ab
    cp "$app_selector/main.ab" tests/only.test.ab
    "$compiler" package update
    if "$compiler" test --fast tests/only.test.ab >log 2>&1; then fail 'unlocked test ran'; fi
    grep -Fq 'E_PACKAGE_IMPORT' log || fail "missing diagnostic detail" log
    grep -Fq 'project entry' log || fail "missing diagnostic detail" log
    grep -Fq '[dependencies]' log || fail "missing diagnostic detail" log
    grep -Fq 'ablac package update' log || fail "missing diagnostic detail" log
    printf '\n[dependencies]\ndep = { git = "file://%s", branch = "main" }\n' "$dep" >>abla.toml
    "$compiler" package update
    "$compiler" test --fast tests/only.test.ab
)

# A path import reads a sibling checkout that has a lock and a prepared copy of its own. Where both locks name the same revision
# and digest, the project's copy is the one built: it is hash checked, its trusted code is judged by the project's grants, and
# its classes are the ones the project's own import sees.
native=$test_root/native
lib=$test_root/lib
user=$test_root/user
mkdir -p "$native" "$lib" "$user"
(
    git -C "$native" init --quiet --initial-branch=main
    printf 'name = "native"\nversion = "0.1.0"\nentry = "native.ab"\n' >"$native/abla.toml"
    printf 'class Reading(val value: int)\ntrusted fun read(): Reading = Reading(7)\n' >"$native/native.ab"
    commit() { git -C "$native" add -A && git -C "$native" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c; }
    commit
    provider="import gitImportSource(\"native\", \"file://$native\", \"branch\", \"main\")"
    grant='[dependencyCompileCapabilities]\nnative = ["trusted.native"]\n'
    printf "name = \"lib\"\nversion = \"0.1.0\"\nentry = \"lib.ab\"\n\n$grant" >"$lib/abla.toml"
    printf '%s\nfun libReading(): Reading = read()\n' "$provider" >"$lib/lib.ab"
    printf "name = \"user\"\nversion = \"0.1.0\"\nentry = \"main.ab\"\n\n$grant" >"$user/abla.toml"
    printf 'import "abla/io"\nimport "../lib/lib.ab"\n%s\nfun main { val r: Reading = libReading(); println("read=${r.value}") }\n' "$provider" >"$user/main.ab"
    log=$test_root/sibling.log
    (cd "$lib" && "$compiler" package update) >"$log" 2>&1 || fail 'the sibling has no lock' "$log"
    (cd "$user" && "$compiler" package update) >"$log" 2>&1 || fail 'the project has no lock' "$log"
    cd "$user"
    n=0
    reads() {
        n=$((n + 1))
        "$compiler" run --fast --offline --cache-dir "$test_root/cache-sibling-$n" "$@" >"$log" 2>&1 || fail "$what" "$log"
        grep -q '^read=7$' "$log" || fail "$what" "$log"
    }
    refuses() {
        n=$((n + 1))
        if "$compiler" run --fast --offline --cache-dir "$test_root/cache-sibling-$n" --project . >"$log" 2>&1; then fail "$what" "$log"; fi
        grep -Fq "$1" "$log" || fail "$what" "$log"
    }
    what='a sibling with the same locked package was refused'
    reads --project .
    reads main.ab
    what="the sibling's unchecked copy was read"
    theirs=$lib/.abla/packages/native/source/native.ab
    chmod u+w "$theirs"
    sed 's/Reading(7)/Reading(9)/' "$theirs" >"$theirs.new" && mv "$theirs.new" "$theirs"
    reads --project .
    what="the sibling's grant stood in for the project's"
    cp abla.toml granted.toml
    sed '/trusted.native/d' granted.toml >abla.toml
    refuses E_PACKAGE_TRUSTED_DENIED
    mv granted.toml abla.toml
    what='a sibling that prepared nothing was refused'
    mv "$lib/.abla" "$lib/prepared"
    reads --project .
    mv "$lib/prepared" "$lib/.abla"
    what='a sibling locked at another revision was accepted'
    printf '// later\n' >>"$native/native.ab"
    commit
    (cd "$lib" && "$compiler" package update) >"$log" 2>&1 || fail 'the sibling did not update' "$log"
    refuses E_PACKAGE_LOCK_DISAGREEMENT
)
echo "package provider lock: a sibling checkout uses the project's copy of a package both lock"
