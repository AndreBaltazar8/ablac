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

# Windows has no executable bit, and git there writes a link as a file with its target: a package with either has the locked digest all the
# same, as the fetched tree's modes are kept beside each copy. A git that sees no modes and makes no links stands for it here.
mkdir -p "$test_root/plain-bin" "$test_root/tools-dep/tools"
printf '#!/bin/sh\nexec "%s" -c core.fileMode=false -c core.symlinks=false "$@"\n' "$real_git" > "$test_root/plain-bin/git"
chmod +x "$test_root/plain-bin/git"
tools_dep=$test_root/tools-dep
git -C "$tools_dep" init --quiet --initial-branch=main
printf 'name = "tooldep"\nversion = "0.1.0"\nentry = "dep.ab"\n' > "$tools_dep/abla.toml"
echo 'fun depValue(): int = 7' > "$tools_dep/dep.ab"
printf '#!/bin/sh\n' | tee "$tools_dep/tools/run it.sh" "$tools_dep/tools/olá.sh" > "$tools_dep/tools/not-executable.sh"
chmod +x "$tools_dep/tools/run it.sh" "$tools_dep/tools/olá.sh"
ln -s dep.ab "$tools_dep/link.ab"
git -C "$tools_dep" add -A && git -C "$tools_dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c
host=plain
on_host() { # cache, arguments: ablac with the git of the host
    local path=$PATH
    if [ "$host" = plain ]; then path=$test_root/plain-bin:$PATH; fi
    PATH=$path ABLA_PACKAGE_CACHE=$test_root/$1 "$compiler" "${@:2}" > "$test_root/modes.log" 2>&1
}
new_user() { # directory
    mkdir -p "$1"
    printf 'name = "app"\nversion = "0.1.0"\nentry = "main.ab"\n\n[dependencies]\ntooldep = { git = "%s", branch = "main" }\n' "$tools_dep" > "$1/abla.toml"
    printf 'import gitImportSource("tooldep", "%s", "branch", "main")\nfun main: int = depValue()\n' "$tools_dep" > "$1/main.ab"
}
runs() { # cache, directory, what: an offline build from what is there, and its program
    rm -rf "$2/.abla"
    (cd "$2" && on_host "$1" build main.ab --offline --no-cache --fast -o app) || fail "$3: no offline build" "$test_root/modes.log"
    local status=0
    "$2/app" || status=$?
    [ "$status" = 7 ] || fail "$3: the program ended with $status"
}
refused() { # cache, directory, what
    rm -rf "$2/.abla"
    if (cd "$2" && on_host "$1" build main.ab --offline --no-cache --fast -o app); then fail "$3 was accepted"; fi
    grep -q 'E_PACKAGE_VENDOR_DIGEST_MISMATCH' "$test_root/modes.log" || fail "$3: another refusal" "$test_root/modes.log"
}
user=$test_root/modes-user
new_user "$user"
on_host modes-1 package update --project "$user" || fail 'update of a package with an executable file failed' "$test_root/modes.log"
runs modes-1 "$user" 'after update'
rm -rf "$user/.abla"
on_host modes-2 package install --project "$user" || fail 'install of a package with an executable file failed' "$test_root/modes.log"
runs modes-2 "$user" 'after install'
# What 0.2.117 left in the cache and in .abla/packages has no modes beside it: each command fetches or prepares it again.
forget() { # directories: what is in them as an older ablac left it, not yet hashed by this one
    find "$@" -name '*.abla-modes' -exec rm {} +
    rm -rf "$test_root/modes-2/verified"
}
for command in install update vendor; do
    forget "$test_root/modes-2" "$user"
    on_host modes-2 package "$command" --project "$user" || fail "$command: a cache entry without modes was not fetched again" "$test_root/modes.log"
    [ -n "$(find "$test_root/modes-2" -name '*.abla-modes')" ] || fail "$command: the entry fetched again has no modes"
    rm -rf "$user/vendor"
done
forget "$test_root/modes-2" "$user"
(cd "$user" && on_host modes-2 build main.ab --no-cache --fast -o app) || fail 'a build did not fetch again what has no modes' "$test_root/modes.log"
forget "$user"
(cd "$user" && on_host modes-2 build main.ab --offline --no-cache --fast -o app) || fail 'a prepared copy without modes was not prepared again' "$test_root/modes.log"
on_host modes-2 package vendor --project "$user" || fail 'vendor of a package with an executable file failed' "$test_root/modes.log"
runs modes-none "$user" 'vendored'
on_host modes-none package vendor --project "$user" --offline || fail 'a vendored copy could not be vendored again' "$test_root/modes.log"
runs modes-none "$user" 'vendored twice'

# A project vendored on Linux, committed and checked out there: with the modes, and without them as an older ablac left it.
host=linux
moved=$test_root/modes-moved
new_user "$moved"
on_host modes-3 package update --project "$moved" && on_host modes-3 package vendor --project "$moved" || fail 'vendor on this host failed' "$test_root/modes.log"
list=vendor/tooldep.abla-modes
printf '120000 link.ab\n100755 tools/olá.sh\n100755 tools/run it.sh\n' | LC_ALL=C sort > "$test_root/modes.expected"
LC_ALL=C sort "$moved/$list" | cmp - "$test_root/modes.expected" || fail 'vendor wrote other modes' "$moved/$list"
rm -rf "$moved/.abla" "$moved/app"
git -C "$moved" init --quiet --initial-branch=main
git -C "$moved" add -A && git -C "$moved" -c user.name=t -c user.email=t@example.invalid commit --quiet -m c
"$test_root/plain-bin/git" clone --quiet "$moved" "$test_root/modes-clone"
clone=$test_root/modes-clone
chmod -x "$clone/vendor/tooldep/tools/"*.sh
[ ! -L "$clone/vendor/tooldep/link.ab" ] || fail 'the clone has a link'
host=plain
runs modes-none "$clone" 'vendored on Linux'
cp "$clone/$list" "$test_root/list"
sed 's/$/\r/' "$test_root/list" > "$clone/$list"
runs modes-none "$clone" 'a list with CRLF'
# The list vouches for nothing: the digest covers it with the files.
{ cat "$test_root/list"; echo '100755 dep.ab'; } > "$clone/$list"
refused modes-none "$clone" 'a list with a file too many'
grep -v 'run it' "$test_root/list" > "$clone/$list"
refused modes-none "$clone" 'a list with a file too few'
head -c 30 "$test_root/list" > "$clone/$list"
refused modes-none "$clone" 'a truncated list'
head -c 65536 /dev/urandom > "$clone/$list"
refused modes-none "$clone" 'a list of random bytes'
printf '100755 ../../main.ab\n100755 /etc/passwd\n100755 \n120000\n160000 dep.ab\n100755 tools/run it.sh\0x\n' > "$clone/$list"
refused modes-none "$clone" 'a list of other paths and modes'
: > "$clone/$list"
refused modes-none "$clone" 'an empty list'
rm "$clone/$list"; mkdir "$clone/$list"
refused modes-none "$clone" 'a directory for a list'
rmdir "$clone/$list"
cp "$test_root/list" "$clone/$list"
cp "$clone/vendor/tooldep/dep.ab" "$test_root/dep.saved"
echo 'fun depValue(): int = 8' > "$clone/vendor/tooldep/dep.ab"
refused modes-none "$clone" 'a changed file'
cp "$test_root/dep.saved" "$clone/vendor/tooldep/dep.ab"
rm "$clone/$list"
runs modes-none "$clone" 'vendored by an older ablac, in a repository'
on_host modes-none package vendor --project "$clone" --offline || fail 'an older vendored copy could not be vendored again' "$test_root/modes.log"
cmp "$clone/$list" "$test_root/list" || fail 'vendoring again wrote another list'
rm -rf "$clone/$list" "$clone/.git"
refused modes-none "$clone" 'a copy nothing tells the modes of'
# The list goes with the files it is for.
host=linux
git -C "$tools_dep" rm --quiet -r tools link.ab && git -C "$tools_dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m plain
on_host modes-3 package update --project "$moved" && on_host modes-3 package vendor --project "$moved" || fail 'vendor of the next revision failed' "$test_root/modes.log"
[ -f "$moved/vendor/tooldep/dep.ab" ] && [ ! -e "$moved/$list" ] || fail 'a list stayed after its files were gone'
# A package of plain files gets no list, so its vendored copy is what it was.
[ -z "$(find "$test_root/cache-fake" "$test_root/cache-fake-2" -name '*.abla-modes')" ] || fail 'a package of plain files has a list of modes'
echo "package git source: executable files and links keep the locked digest where there are no modes or links"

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
