#!/usr/bin/env bash
# A dependency's git source and selector are data for git, never options or transports: a manifest (or an abla.lock)
# whose source or selector begins with `-`, names a `<transport>::` helper, or uses a revision expression is refused
# with a package diagnostic before any git call, and nothing it names runs. Each shape is tried through the manifest
# (`package update`) and, for sources, through a lock (`build`). A normal local repository still resolves.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d "$project_root/build/package-git-source.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
export ABLA_SYSROOT=$project_root ABLA_CACHE_DIR=$project_root/build/.abla-cache
export GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1
touch "$GIT_CONFIG_GLOBAL"
fail() { printf 'package git source: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }
marker=$test_root/ran

app=$test_root/app
mkdir -p "$app"
printf 'fun main: int = 0\n' > "$app/main.ab"

# Manifest shapes: source and selector.
n=0
try_manifest() {
    n=$((n + 1))
    local source=$1 selector_key=$2 selector=$3
    rm -f "$marker" "$app/abla.lock"
    printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n\n[dependencies]\nevil = { git = "%s", %s = "%s" }\n' \
        "$source" "$selector_key" "$selector" > "$app/abla.toml"
    if ABLA_PACKAGE_CACHE=$test_root/cache-$n "$compiler" package update --project "$app" > "$test_root/m$n.log" 2>&1; then
        fail "update accepted source '$source' with $selector_key '$selector'" "$test_root/m$n.log"
    fi
    [ ! -e "$marker" ] || fail "source '$source' with $selector_key '$selector' ran a command" "$test_root/m$n.log"
    grep -q 'E_PACKAGE' "$test_root/m$n.log" || fail "no package diagnostic for source '$source' with $selector_key '$selector'" "$test_root/m$n.log"
}
try_manifest "--upload-pack=touch $marker" tag v1
try_manifest "--upload-pack=touch $marker" branch main
try_manifest "--upload-pack=touch $marker" rev 0123456789abcdef0123456789abcdef01234567
try_manifest "-u" tag v1
try_manifest "ext::sh -c touch% $marker" tag v1
try_manifest "ext::sh -c touch% $marker" branch main
try_manifest "https://example.invalid/x.git" tag "--upload-pack=touch $marker"
try_manifest "https://example.invalid/x.git" tag "../other"
try_manifest "https://example.invalid/x.git" branch "-x"

# Lock shapes: a committed abla.lock is as untrusted as a manifest.
m=0
try_lock() {
    m=$((m + 1))
    local source=$1 revision=$2 selector=$3
    rm -f "$marker"
    printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n\n[dependencies]\nevil = { git = "https://example.invalid/x.git", tag = "v1" }\n' > "$app/abla.toml"
    printf 'version = 2\n\n[[package]]\nname = "evil"\nprovider = "git"\nidentity = "git:https://example.invalid/x.git"\nsource = "%s"\nselector-kind = "tag"\nselector = "%s"\nrevision = "%s"\ndigest = "0123456789abcdef0123456789abcdef01234567"\nentry = "entry.ab"\n' \
        "$source" "$selector" "$revision" > "$app/abla.lock"
    printf 'import github("owner/evil")\nfun main: int = 0\n' > "$app/main.ab"
    if ABLA_PACKAGE_CACHE=$test_root/lcache-$m "$compiler" build "$app/main.ab" -o "$test_root/out$m" > "$test_root/l$m.log" 2>&1; then
        fail "a lock with source '$source' was accepted" "$test_root/l$m.log"
    fi
    [ ! -e "$marker" ] || fail "a lock with source '$source' ran a command" "$test_root/l$m.log"
}
good=0123456789abcdef0123456789abcdef01234567
try_lock "--upload-pack=touch $marker" "$good" v1
try_lock "ext::sh -c touch% $marker" "$good" v1
try_lock "https://example.invalid/x.git" "../../../../tmp/x" v1
try_lock "https://example.invalid/x.git" "$good" "-x"

# A normal local repository still resolves.
dep=$test_root/dep
mkdir -p "$dep"
git -C "$dep" init --quiet --initial-branch=main
printf 'name = "dep"\nversion = "0.1.0"\nentry = "dep.ab"\n' > "$dep/abla.toml"
echo 'fun depValue(): int = 1' > "$dep/dep.ab"
git -C "$dep" add -A && git -C "$dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c
printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n\n[dependencies]\ndep = { git = "%s", branch = "main" }\n' "$dep" > "$app/abla.toml"
rm -f "$app/abla.lock"
printf 'fun main: int = 0\n' > "$app/main.ab"
ABLA_PACKAGE_CACHE=$test_root/cache-ok "$compiler" package update --project "$app" > "$test_root/ok.log" 2>&1 ||
    fail 'a local repository dependency no longer resolves' "$test_root/ok.log"
grep -q '^name = "dep"' "$app/abla.lock" || fail 'the lock lacks the local dependency' "$app/abla.lock"

echo "package git source: options, transports and revision expressions in a source or selector are refused; a local repository still resolves"

# Every git command of update, install, vendor and an offline build gets core.longpaths (Git for Windows stops at 260 characters without it), and a
# step that fails is named: a git on PATH that logs its arguments and can fail one command.
real_git=$(command -v git)
mkdir -p "$test_root/bin"
cat > "$test_root/bin/git" <<FAKE
#!/bin/sh
printf '%s\n' "\$*" >> "$test_root/git-calls"
if [ -n "\${FAIL_GIT:-}" ]; then case " \$* " in *" \$FAIL_GIT "*) exit 9 ;; esac; fi
if [ -n "\${LOCK_CACHE:-}" ]; then case " \$* " in *" status --porcelain "*) chmod a-w "\$LOCK_CACHE" ;; esac; fi
exec "$real_git" "\$@"
FAKE
chmod +x "$test_root/bin/git"
with_fake() { PATH=$test_root/bin:$PATH ABLA_PACKAGE_CACHE=$test_root/$1 "$compiler" "${@:2}" > "$test_root/fake.log" 2>&1; }
rm -f "$app/abla.lock"
with_fake cache-fake package update --project "$app" || fail 'update through a logging git failed' "$test_root/fake.log"
with_fake cache-fake-2 package install --project "$app" || fail 'install through a logging git failed' "$test_root/fake.log"
with_fake cache-fake-2 package vendor --project "$app" || fail 'vendor through a logging git failed' "$test_root/fake.log"
for command in ls-remote init remote fetch ls-tree checkout rev-parse status add write-tree; do
    grep -qE "(^| )$command( |\$)" "$test_root/git-calls" || fail "no git $command was logged" "$test_root/git-calls"
done
if grep -v -e '-c core.longpaths=true ' "$test_root/git-calls" > "$test_root/short"; then fail 'a git command without core.longpaths' "$test_root/short"; fi
rm -rf "$app/vendor"
for step in init:'git init' remote:'git remote add' fetch:'git fetch' checkout:'git checkout' rev-parse:'the check that the checkout is at this revision'; do
    rm -f "$app/abla.lock"
    if FAIL_GIT=${step%%:*} with_fake "cache-fail-${step%%:*}" package update --project "$app"; then fail "update passed without git ${step%%:*}"; fi
    grep -qF "could not be fetched and validated: ${step#*:} failed" "$test_root/fake.log" || fail "the failed step is not named '${step#*:}'" "$test_root/fake.log"
done
if [ "$(id -u)" != 0 ]; then
    mkdir -p "$test_root/cache-locked/git/dep"
    rm -f "$app/abla.lock"
    if LOCK_CACHE=$test_root/cache-locked/git/dep with_fake cache-locked package update --project "$app"; then fail 'update passed with a cache it cannot write'; fi
    chmod u+w "$test_root/cache-locked/git/dep"
    grep -qE "E_PACKAGE_FETCH.*could not be renamed to .*\(errno 13\)" "$test_root/fake.log" || fail 'a refused rename is not reported with its error' "$test_root/fake.log"
fi
echo "package git source: every git command gets core.longpaths, and a failed step or rename is named"

# Two parents requesting the same URL at different tags must explain
# which requirements to align. Substitute a local repository even if a
# regression tries to fetch the synthetic URL below.
git -C "$dep" tag v1
echo 'fun depValue(): int = 2' >"$dep/dep.ab"
git -C "$dep" -c user.name=t -c user.email=t@example.invalid commit -qam second
git -C "$dep" tag v2
export ABLA_PACKAGE_CACHE="$test_root/cache-diamond"
parent_package() {
    local dir="$test_root/$1"
    mkdir -p "$dir"
    if [[ ! -d $dir/.git ]]; then git -C "$dir" init -q --initial-branch=main; fi
    printf 'name = "%s"\nversion = "1"\nentry = "lib.ab"\n\n[dependencies]\ndep = { git = "%s", tag = "%s" }\n' \
        "$1" "$2" "$3" >"$dir/abla.toml"
    echo "fun ${1}Value(): int = 0" >"$dir/lib.ab"
    git -C "$dir" add -A
    git -C "$dir" -c user.name=t -c user.email=t@example.invalid commit -qm "$3"
}
parent_package left "file://$dep" v1
parent_package right "file://$dep" v2
cat >"$app/abla.toml" <<APP
name = "app"
version = "1"
entry = "main.ab"
[dependencies]
left = { git = "file://$test_root/left", branch = "main" }
right = { git = "file://$test_root/right", branch = "main" }
APP
collision() {
    if "$compiler" package update --project "$app" >"$test_root/collision" 2>&1; then fail 'incompatible tags accepted'; fi
    grep -F 'E_PACKAGE_COLLISION' "$test_root/collision"
    grep -F "left requires tag 'v1'" "$test_root/collision"
    grep -F "right requires tag 'v2'" "$test_root/collision"
    grep -F 'help: align' "$test_root/collision"
}
collision
address='https://sample:placeholder@example.invalid/dep'
git config --file "$GIT_CONFIG_GLOBAL" "url.file://$dep.insteadOf" "$address"
parent_package right "$address" v2
collision
grep -F 'https://example.invalid/dep' "$test_root/collision"
if grep -E 'sample|placeholder' "$test_root/collision"; then fail 'printed URL userinfo'; fi
parent_package right "file://$dep" v1
"$compiler" package update --project "$app"
[[ $(grep -c '^name = "dep"$' "$app/abla.lock") == 1 ]]
