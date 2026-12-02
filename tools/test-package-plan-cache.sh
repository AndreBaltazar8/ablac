#!/usr/bin/env bash
# A cached build or run is reused only under the package plan it was made under (OWNER-CACHE). A hit skips the plan
# (which package each module is, what it is granted), so the cache records also list the files that decide it: the locks
# at and above the program's modules, present or absent, and each locked package's copy markers and manifests.
#   - an unchanged project hits, for `build --project` and for `run`;
#   - a new dependency revision whose source is the same but whose abla.toml no longer declares the capability its `#`
#     site requests: a fresh build refuses it (E_COMPILE_CAPABILITY_UNDECLARED), and so do the cached build and run (the
#     record names the old lock and manifest), where the previous compiler reused the object and printed the value read
#     at compile time;
#   - a lock that appears nearer a module (one naming no package) makes the run a miss: an absent lock is not listed, so
#     one that appears changes the list;
#   - the lock row removed: the cached run is refused as a fresh one is (the copy is not the package);
#   - a hit takes an unchanged module by its status (size, inode, change time) without reading it, and a module rewritten
#     in place with the same size and its modification time put back is read again: a miss, and the new text runs.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
out=$(mktemp -d "$project_root/build/package-plan-cache.XXXXXX")
trap 'rm -rf -- "$out"' EXIT
export ABLA_SYSROOT=$project_root ABLA_PACKAGE_CACHE=$out/packages ABLA_GRANT_PROBE=probe-value-5e2
export GIT_CONFIG_GLOBAL=$out/gitconfig GIT_CONFIG_NOSYSTEM=1
touch "$GIT_CONFIG_GLOBAL"
fail() { printf 'package plan cache: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }

dep=$out/quiet-dep app=$out/app
mkdir -p "$dep/src" "$app/src"
git -C "$dep" init --quiet --initial-branch=main
printf 'name = "quiet-dep"\nversion = "0.1.0"\nentry = "src/quiet-dep.ab"\ncompileCapabilities = ["environment"]\n' > "$dep/abla.toml"
cat > "$dep/src/quiet-dep.ab" <<'EOF'
import "abla/compiler"
#compilerGrant("environment")
val taken = #compilerEnvironment("ABLA_GRANT_PROBE")
fun dependencyValue: string = taken
EOF
commit() { git -C "$dep" add -A && git -C "$dep" -c user.name=t -c user.email=t@example.invalid commit --quiet -m "$1"; }
commit v1
printf 'name = "grants-app"\nversion = "0.1.0"\nentry = "src/main.ab"\ncompileCapabilities = ["environment"]\n' > "$app/abla.toml"
printf 'compile fun dependencySource(): ImportSource = gitImportSource("quiet-dep", "%s", "branch", "main")\n' "$dep" > "$app/src/provider.ab"
cat > "$app/src/main.ab" <<'EOF'
import "abla/io"
import "provider.ab"
import dependencySource()
fun main { println("dependency value: '${dependencyValue()}'") }
EOF

# step <name> <command...>: its status in $status, its output in $out/<name>.log.
step() { local name=$1; shift; status=0; "$@" > "$out/$name.log" 2>&1 || status=$?; }
build() { step "$1" env ABLA_CACHE_DIR="$2" "$compiler" build --project "$app" --fast --offline; }
run() { step "$1" env ABLA_JIT_CACHE_TRACE=1 bash -c 'cd "$1" && shift && exec "$@"' _ "$app" "$compiler" run --cache-dir "$2" src/main.ab; }
value="dependency value: '$ABLA_GRANT_PROBE'"

step update1 "$compiler" package update --project "$app"
[[ $status == 0 ]] || fail 'package update failed' "$out/update1.log"
build build1 "$out/build-cache"
[[ $status == 0 ]] && "$app/build/grants-app" | grep -x "$value" >/dev/null || fail 'the first build does not give the value' "$out/build1.log"
run run1 "$out/run-cache"
[[ $status == 0 ]] && grep -qx "$value" "$out/run1.log" || fail 'the first run does not give the value' "$out/run1.log"
run run1-again "$out/run-cache"
grep -q '^\[jit-cache\] hit ' "$out/run1-again.log" || fail 'an unchanged project does not hit the run cache' "$out/run1-again.log"
rm -f "$app/build/grants-app"
build build1-again "$out/build-cache"
[[ $status == 0 && -x $app/build/grants-app ]] || fail 'an unchanged project does not build again' "$out/build1-again.log"

# v2: the same source; its manifest no longer declares `environment`.
printf 'name = "quiet-dep"\nversion = "0.1.0"\nentry = "src/quiet-dep.ab"\n' > "$dep/abla.toml"
commit v2
step update2 "$compiler" package update --project "$app"
[[ $status == 0 ]] || fail 'package update to v2 failed' "$out/update2.log"
refused() {
    [[ $status != 0 ]] || fail "$1: built or ran under the new manifest" "$out/$1.log"
    grep -q E_COMPILE_CAPABILITY_UNDECLARED "$out/$1.log" || fail "$1: not refused for the undeclared capability" "$out/$1.log"
    ! grep -q "$ABLA_GRANT_PROBE" "$out/$1.log" || fail "$1: printed the value read at compile time" "$out/$1.log"
}
build build2-fresh "$out/build-cache-fresh"
refused build2-fresh
rm -f "$app/build/grants-app"
build build2-cached "$out/build-cache"
refused build2-cached
run run2-fresh "$out/run-cache-fresh"
refused run2-fresh
run run2-cached "$out/run-cache"
refused run2-cached

# Back to v1's manifest, then the lock row removed: the run that hit before is not reused.
printf 'name = "quiet-dep"\nversion = "0.1.0"\nentry = "src/quiet-dep.ab"\ncompileCapabilities = ["environment"]\n' > "$dep/abla.toml"
commit v3
step update3 "$compiler" package update --project "$app"
run run3 "$out/run-cache"
[[ $status == 0 ]] && grep -qx "$value" "$out/run3.log" || fail 'the run at v3 does not give the value' "$out/run3.log"
# A lock that appears nearer a module (src/, naming no package: the lookup goes on past it) changes what the plan reads:
# the run is planned again, not taken from the cache, and gives the same value.
run run3-again "$out/run-cache"
grep -q '^\[jit-cache\] hit ' "$out/run3-again.log" || fail 'the run at v3 does not hit its own record' "$out/run3-again.log"
printf 'version = 1\n' > "$app/src/abla.lock"
run run3-nearer "$out/run-cache"
! grep -q '^\[jit-cache\] hit ' "$out/run3-nearer.log" || fail 'a run with a new lock nearer its module hit the cache' "$out/run3-nearer.log"
rm -- "$app/src/abla.lock"
mv "$app/abla.lock" "$out/abla.lock.saved"
run run3-nolock "$out/run-cache"
[[ $status != 0 ]] || fail 'a run with the lock removed was taken from the cache' "$out/run3-nolock.log"
! grep -q '^\[jit-cache\] hit ' "$out/run3-nolock.log" || fail 'a run with the lock removed hit the cache' "$out/run3-nolock.log"
mv "$out/abla.lock.saved" "$app/abla.lock"

# A hit takes a module whose size, inode and change time are the recorded ones without reading it (records made two
# seconds after its last change, so the change time stands for its contents); one rewritten in place with the same size
# and its modification time put back has a new change time, so it is read again, and the run is a miss.
sleep 3
run run4 "$out/run-cache-status"
[[ $status == 0 ]] && grep -qx "$value" "$out/run4.log" || fail 'the run at v3 does not give the value again' "$out/run4.log"
run run4-again "$out/run-cache-status"
grep -q '^\[jit-cache\] hit ' "$out/run4-again.log" || fail 'an unchanged module is not a hit' "$out/run4-again.log"
touch -r "$app/src/main.ab" "$out/main.time"
sed -i 's/dependency value/dependency VALUE/' "$app/src/main.ab"
touch -r "$out/main.time" "$app/src/main.ab"
# (Past the two seconds, so a status that matches would be trusted: only the change time tells the rewrite apart.)
sleep 3
run run4-rewritten "$out/run-cache-status"
! grep -q '^\[jit-cache\] hit ' "$out/run4-rewritten.log" || fail 'a module rewritten with its size and time kept was taken from the cache' "$out/run4-rewritten.log"
grep -qx "dependency VALUE: '$ABLA_GRANT_PROBE'" "$out/run4-rewritten.log" || fail 'the rewritten module did not run' "$out/run4-rewritten.log"
echo "package plan cache: a cached build or run is reused only under the same locks and dependency manifests"
