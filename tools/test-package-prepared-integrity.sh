#!/usr/bin/env bash
# A prepared copy (.abla/packages/<name>) is what an import of the package reads, so a build checks that its files are
# the locked tree, not only that its revision and digest marker files say so. Here the copy's source is changed after
# it was prepared (as a restored CI cache, a stray commit of .abla or another package's compile-time write could) and
# its markers are left alone: a single-file build, a project build of a vendored project and a single-file build of a
# vendored project all run the locked code, never the changed copy. Git fetches go to a local repository.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d "$project_root/build/package-prepared.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
export ABLA_SYSROOT=$project_root ABLA_CACHE_DIR=$project_root/build/.abla-cache
export GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1 ABLA_PACKAGE_CACHE=$test_root/cache
fail() { printf 'package prepared copy: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }
touch "$GIT_CONFIG_GLOBAL"

dep=$test_root/dep
mkdir -p "$dep/src"
git -C "$dep" init --quiet --initial-branch=main
printf 'name = "dep"\nversion = "0.1.0"\nentry = "src/dep.ab"\n' > "$dep/abla.toml"
echo 'fun depValue(): int = 1' > "$dep/src/dep.ab"
git -C "$dep" add -A && git -C "$dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c

app=$test_root/app
mkdir -p "$app"
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n\n[dependencies]\ndep = { git = "%s", branch = "main" }\n' "$dep" > "$app/abla.toml"
cat > "$app/main.ab" <<'T'
import "package/dep"
fun main: int = depValue() + 41
T
"$compiler" package update --project "$app" > "$test_root/update.log" 2>&1 || fail 'update failed' "$test_root/update.log"

# A fresh checkout has its lock and sources, but no prepared copy. Checking
# hints must leave both the project and the package cache alone.
fix_install_hint() (
    local fresh=$test_root/checkout log=$test_root/check.log status
    mkdir "$fresh"
    cp "$app"/{abla.toml,abla.lock} "$fresh/"
    printf 'import gitImportSource("dep", "%s", "branch", "main")\nfun main: int = depValue() + 41\n' "$dep" > "$fresh/main.ab"
    cd "$fresh"
    check_install() {
        local expected=$1
        status=0
        "$compiler" fix --check main.ab >"$log" 2>&1 || status=$?
        [[ $status == 2 && ! -e .abla ]] || fail "fix installed a package or returned $status" "$log"
        grep -Fx "help: run \`ablac package install$expected\` in the project directory before checking fixes" "$log" >/dev/null ||
            fail "wrong install hint" "$log"
    }
    cp -R "$ABLA_PACKAGE_CACHE" "$test_root/cache-before"
    cp -R "$fresh" "$test_root/project-before"
    check_install ' --offline'
    diff -r "$test_root/cache-before" "$ABLA_PACKAGE_CACHE"
    diff -r "$test_root/project-before" "$fresh"
    ABLA_PACKAGE_CACHE=$test_root/absent check_install ''
    [[ ! -e "$test_root/absent" ]] || fail "fix created an empty cache"
    # Marker files alone don't make an offline install possible.
    echo 'fun depValue(): int = 2' > "$test_root"/cache-before/git/dep/*/source/src/dep.ab
    ABLA_PACKAGE_CACHE=$test_root/cache-before check_install ''
    "$compiler" package install --offline >"$log" 2>&1 || fail "offline control" "$log"
    "$compiler" fix --check main.ab >"$log" 2>&1 || fail "installed control" "$log"
    if grep -F 'package install' "$log" >/dev/null; then fail 'installed package got an install hint' "$log"; fi
)
fix_install_hint

# A failed verification must stop before any fallback or replacement. Use
# fresh copies with no fingerprint record, including the content-provider
# build path. For the copy case let the cache hash succeed first.
digest_failures() (
    local seed=$1 mode step dir search expected status calls tool entry errors=0
    export REAL_GIT
    REAL_GIT=$(command -v git)
    mkdir "$test_root/stub" "$test_root/no-git"
    # Keep the compiler launcher and its resource limits working without Git.
    for tool in bash dirname basename readlink opt timeout prlimit setpriv ps awk sleep; do
        if type -P "$tool" >/dev/null; then ln -s "$(type -P "$tool")" "$test_root/no-git/$tool"; fi
    done
    cat > "$test_root/stub/git" <<'GIT'
#!/usr/bin/env bash
for arg in "$@"; do
    if [[ $arg == "$FAIL_STEP" ]]; then
        echo "$arg" >> "$TRACE"
        if [[ $MODE == copy && $(wc -l < "$TRACE") -eq 1 ]]; then break; fi
        if [[ $MODE == malformed ]]; then echo "no tree ID"; exit 0; fi
        if [[ $MODE == dirty ]]; then echo " M lib.ab"; exit 0; fi
        echo "stub: cannot $arg" >&2
        exit 73
    fi
done
exec "$REAL_GIT" "$@"
GIT
    chmod +x "$test_root/stub/git"
    # A checkout that could not be inspected differs from a dirty one.
    for mode in failed dirty; do
        dir="$test_root/checkout-$mode"
        mkdir "$dir"
        cp "$app"/{main.ab,abla.toml,abla.lock} "$dir/"
        export ABLA_PACKAGE_CACHE="$dir/cache"
        if MODE="$mode" TRACE="$dir/trace" FAIL_STEP=status PATH="$test_root/stub:$PATH" \
            "$compiler" package install --project "$dir" > "$dir/log" 2>&1; then fail "accepted $mode checkout"; fi
        if [[ $mode == failed ]]; then
            grep -q 'E_PACKAGE_DIGEST_CHECK.*git status exited with status 73' "$dir/log" &&
                grep -q 'stub: cannot status' "$dir/log" || { cat "$dir/log" >&2; errors=$((errors + 1)); }
        else
            grep -q "E_PACKAGE_DIGEST_MISMATCH.*its checkout" "$dir/log" || fail "dirty checkout" "$dir/log"
        fi
    done
    for mode in prepared vendored cache install copy; do
        for step in init add write-tree missing; do
            [[ $mode == copy && $step == missing ]] && continue
            dir="$test_root/failure-$mode-$step"
            mkdir "$dir"
            cp "$seed"/{main.ab,provider.ab,abla.toml,abla.lock} "$dir/"
            export ABLA_PACKAGE_CACHE="$dir/cache"
            set -- build --project . --fast -o out
            case "$mode" in
                prepared|install) cp -R "$seed/.abla" "$dir/" ;;
                vendored) cp -R "$seed/vendor" "$dir/" ;;
                cache|copy) export ABLA_PACKAGE_CACHE="$test_root/cache" ;;
            esac
            if [[ $mode == install || $mode == copy ]]; then set -- package install --project .; fi
            cd "$dir"
            calls=1
            if [[ $mode == copy ]]; then calls=2; fi
            search="$test_root/stub:$PATH"
            expected="git $step exited with status 73"
            if [[ $step == missing ]]; then
                search="$test_root/no-git"
                expected="git init failed to start"
            fi
            status=0
            MODE="$mode" TRACE="$dir/trace" FAIL_STEP="$step" PATH="$search" \
                "$compiler" "$@" --offline > stdout 2> log || status=$?
            if [[ $status == 0 ]] || ! grep -Fq 'error[E_PACKAGE_DIGEST_CHECK]' log ||
                ! grep -Fq "$expected" log || grep -Eq 'E_PACKAGE_(OFFLINE_MISS|CACHE_MISS|.*DIGEST_MISMATCH)' log ||
                [[ $step != missing && ( ! -f trace || $(wc -l < trace) -ne $calls ) ]] ||
                { [[ $step != missing ]] && ! grep -Fq "stub: cannot $step" log; }; then
                echo "digest failure: $mode $step returned $status" >&2
                cat log >&2
                errors=$((errors + 1))
            fi
            cmp abla.lock "$seed/abla.lock" || fail "digest failure changed the lock"
            if [[ $mode == prepared || $mode == install ]]; then
                diff -r "$seed/.abla/packages" .abla/packages || fail "failed check replaced the prepared copy"
            fi
            if [[ $mode == copy || $mode == cache ]]; then
                [[ ! -e .abla/packages/generated ]] || fail "published an unchecked copy"
            fi
        done
    done
    [[ $errors == 0 ]] || fail "$errors digest failures misreported"

    # Failure to obtain a tree ID is not a successful mismatch. A cache
    # should never replace a prepared copy on an error reading its files.
    cd "$test_root/failure-prepared-init"
    export ABLA_PACKAGE_CACHE="$test_root/cache"
    if MODE=malformed TRACE="$PWD/invalid" FAIL_STEP=write-tree PATH="$test_root/stub:$PATH" \
        "$compiler" package install --offline > log 2>&1; then fail "accepted malformed tree ID"; fi
    grep -q 'E_PACKAGE_DIGEST_CHECK.*git write-tree returned an invalid tree ID' log || fail "invalid tree ID" log
    if [[ $EUID != 0 ]]; then
        chmod 000 .abla/packages/generated/source-url
        if "$compiler" package install --offline > log 2>&1; then fail "accepted unreadable marker"; fi
        chmod 600 .abla/packages/generated/source-url
        grep -q 'E_PACKAGE_DIGEST_CHECK.*source-url.*cannot read marker' log || fail "marker read error" log
    fi

    # A missing marker is a miss. An inaccessible marker or source is a
    # failed check. A self-referential link forces stat to fail even as root.
    for entry in revision source; do
        dir="$test_root/stat-$entry"
        mkdir "$dir"
        cp "$seed"/{main.ab,provider.ab,abla.toml,abla.lock} "$dir/"
        cp -R "$seed/.abla" "$dir/"
        cd "$dir"
        export ABLA_PACKAGE_CACHE="$dir/cache"
        mv ".abla/packages/generated/$entry" saved
        if "$compiler" package install --offline > log 2>&1; then fail "accepted missing $entry"; fi
        grep -q E_PACKAGE_OFFLINE_MISS log || fail "missing $entry should miss" log
        ln -s "$entry" ".abla/packages/generated/$entry"
        if "$compiler" package install --offline > log 2>&1; then fail "accepted inaccessible $entry"; fi
        grep -q "E_PACKAGE_DIGEST_CHECK.*generated/$entry.*stat failed" log || fail "$entry stat failure" log
    done
)

# Isolate each command: a previous install, build or vendor must not
# supply the copy under test. Exercise both Git and generated packages.
offline_matrix() (
    local seed=$1 kind=$2 state op dir rc expected
    "$compiler" package vendor --offline --project "$seed"
    if [[ $kind == content ]]; then digest_failures "$seed"; fi
    for state in prepared fresh warm vendored; do
        for op in install build-file build-project run-file run-project emit vendor; do
            dir="$test_root/$kind-$state-$op"
            mkdir "$dir"
            cp "$seed"/{main.ab,abla.toml,abla.lock} "$dir/"
            if [ "$kind" = content ]; then cp "$seed/provider.ab" "$dir/"; fi
            export ABLA_PACKAGE_CACHE="$dir/cache"
            case "$state" in
                prepared) cp -R "$seed/.abla" "$dir/" ;;
                warm) export ABLA_PACKAGE_CACHE="$test_root/cache" ;;
                vendored) cp -R "$seed/vendor" "$dir/" ;;
            esac
            cd "$dir"
            expected=0
            case "$op" in
                install|vendor) set -- package "$op" --project . ;;
                build-file) set -- build main.ab --fast --no-cache -o out ;;
                build-project) set -- build --project . --fast --no-cache -o out ;;
                run-file) set -- run main.ab; expected=42 ;;
                run-project) set -- run --project .; expected=42 ;;
                emit) set -- --emit-llvm main.ab ;;
            esac
            rc=0
            "$compiler" "$@" --offline > stdout 2> log || rc=$?
            if [[ $state == fresh || ( $state == prepared && $op == vendor ) ]]; then
                [[ $rc != 0 ]] && grep -q E_PACKAGE_OFFLINE_MISS log || fail "$kind $state $op should miss" log
            else
                [[ $rc == "$expected" ]] || fail "$kind $state $op returned $rc" log
                if [[ $op == build-* ]]; then
                    ./out || rc=$?
                    [[ $rc == 42 ]] || fail "$kind $state $op ran the wrong code"
                fi
            fi
            cmp abla.lock "$seed/abla.lock" || fail "$op changed the lock"
        done
    done
)

generated=$test_root/generated
mkdir "$generated"
printf 'name = "app"\nentry = "main.ab"\ncompileCapabilities = ["environment"]\n' > "$generated/abla.toml"
cat > "$generated/provider.ab" <<'T'
import "abla/compiler"
compile fun generate(): ResolvedImport = resolvedImport("one", "lib.ab", [
    importFile("abla.toml", "name = \"generated\"\nentry = \"lib.ab\"\ncompileCapabilities = [\"environment\"]\n"),
    importFile("lib.ab", "fun answer(): int = 42\n")
])
compile fun dependency(): ImportSource = importSource("generated", "example:generated", "v1", generate)
T
printf 'import "provider.ab"\nimport dependency()\nfun main: int = answer()\n' > "$generated/main.ab"
"$compiler" package update --project "$generated"
offline_matrix "$generated" content
offline_matrix "$app" git
rm -rf "$app/vendor"

# Reusing a local package must still check its files, the project's grants
# and the provider selector. Online content resolution still needs cache.
refuse_project() (
    local dir=$1 code=$2
    shift 2
    cd "$dir"
    export ABLA_PACKAGE_CACHE=$dir/cache
    if "$compiler" "$@" --project . > log 2>&1; then fail "expected $code"; fi
    grep -q "$code" log || fail "expected $code" log
)
local_git=$test_root/git-prepared-build-project
cp -R "$test_root/git-vendored-install/vendor" "$local_git/"
echo 'fun depValue(): int = 2' > "$local_git/vendor/dep/src/dep.ab"
refuse_project "$local_git" E_PACKAGE_VENDOR_DIGEST_MISMATCH run --offline
rm -rf "$local_git/vendor"
echo 'fun depValue(): int = 2' > "$local_git/.abla/packages/dep/source/src/dep.ab"
refuse_project "$local_git" E_PACKAGE_OFFLINE_MISS build --offline
refuse_project "$local_git" E_PACKAGE_OFFLINE_MISS run --offline
local_content=$test_root/content-prepared-run-project
refuse_project "$local_content" E_PACKAGE_CACHE_MISS build
sed '/compileCapabilities/d' "$generated/abla.toml" > "$local_content/abla.toml"
refuse_project "$local_content" E_PACKAGE_CAPABILITY_DENIED run --offline
cp "$generated/abla.toml" "$local_content/"
sed 's/"v1"/"v2"/' "$generated/provider.ab" > "$local_content/provider.ab"
refuse_project "$local_content" E_PACKAGE_LOCK_DISAGREEMENT build --offline

# An online Git build must still fill its external cache.
local_online=$test_root/git-prepared-run-project
ABLA_PACKAGE_CACHE=$local_online/cache "$compiler" build --project "$local_online" --fast -o "$test_root/online"
[ -d "$local_online/cache/git/dep" ] || fail 'online build skipped its Git cache fill'

tamper() { echo 'fun depValue(): int = 2' > "$app/.abla/packages/dep/source/src/dep.ab"; }
# $1 names the case; the rest are the build's arguments. The locked code exits 42, the changed copy 43.
check() {
    local name=$1
    shift
    (cd "$app" && "$compiler" build "$@" -o "$test_root/$name" --fast) > "$test_root/$name.log" 2>&1 ||
        fail "the $name build failed" "$test_root/$name.log"
    set +e; "$test_root/$name"; local status=$?; set -e
    [ "$status" = 42 ] || fail "the $name build read the changed prepared copy (exit $status, want 42)"
}

# The copy is compared with the lock's digest, never with its own markers: a digest marker rewritten to the changed
# files' tree does not make them the locked ones.
tamper_marker() {
    tamper
    local scratch=$test_root/scratch.git
    rm -rf "$scratch" && git init --quiet --bare "$scratch"
    git --git-dir="$scratch" --work-tree="$app/.abla/packages/dep/source" add --all --force -- . ':(exclude).abla-revision' ':(exclude).abla-digest'
    git --git-dir="$scratch" write-tree > "$app/.abla/packages/dep/digest"
}

# A copy that hashed to the digest is recorded by its files' status-change times, so later builds need not hash it (a copy younger
# than two seconds is not recorded). An edit of the same size with the modification time set back is still a change.
check fresh main.ab
sleep 3
check settled main.ab
ls "$ABLA_PACKAGE_CACHE"/verified/* > /dev/null 2>&1 || fail 'a settled prepared copy left no fingerprint record'
file=$app/.abla/packages/dep/source/src/dep.ab
old=$(stat -c %y "$file")
sleep 1
echo 'fun depValue(): int = 2' > "$file"
touch -d "$old" "$file"
[ "$(stat -c %y "$file")" = "$old" ] || fail 'touch -d did not restore the modification time'
# Older than the two seconds a fingerprint ignores: only the status-change time tells this copy from the recorded one.
sleep 3
check same-size-touched main.ab

tamper; check single main.ab
tamper; check project --project .
tamper_marker; check single-marker main.ab
tamper_marker; check project-marker --project .
"$compiler" package vendor --project "$app" > "$test_root/vendor.log" 2>&1 || fail 'vendor failed' "$test_root/vendor.log"
[ -f "$app/vendor/dep/.abla-revision" ] || fail 'vendor wrote no vendor/dep'
tamper; check vendored-project --project .
tamper; check vendored-single main.ab
# That build dropped the changed copy (the import read vendor/); a project build prepares it again from vendor/.
[ ! -e "$app/.abla/packages/dep" ] || fail 'the single-file build of a vendored project kept a changed prepared copy'
check vendored-prepare --project .
tamper_marker; check vendored-single-marker main.ab

# A changed vendored tree is refused by both build kinds, whatever the prepared copy holds.
echo 'fun depValue(): int = 3' > "$app/vendor/dep/src/dep.ab"
for kind in single project; do
    if [ $kind = single ]; then set -- main.ab; else set -- --project .; fi
    if (cd "$app" && "$compiler" build "$@" -o "$test_root/vendor-$kind" --fast) > "$test_root/vendor-$kind.log" 2>&1; then
        fail "the $kind build took a changed vendor/dep" "$test_root/vendor-$kind.log"
    fi
    grep -q E_PACKAGE_VENDOR_DIGEST_MISMATCH "$test_root/vendor-$kind.log" ||
        fail "the $kind build's refusal of a changed vendor/dep is not E_PACKAGE_VENDOR_DIGEST_MISMATCH" "$test_root/vendor-$kind.log"
done
echo "package prepared copy: a changed .abla/packages copy is not built (also with its digest marker rewritten), in single-file, project and vendored builds; a changed vendor/ is refused by both"
