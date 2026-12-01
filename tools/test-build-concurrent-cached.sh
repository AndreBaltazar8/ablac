#!/usr/bin/env bash
set -euo pipefail
# Two cached release builds of one hosted x86-64 Linux output share no intermediate file (the --no-cache forms are in
# tools/test-build-concurrent.sh). One build is held just before its link while another of the same output, of a
# different program, runs from start to end with the same cache; then the first goes on, succeeds and publishes its own
# program. An older compiler failed it: the second build removed out/app.lto-program.o, which the first was about to link.
# (Two builds that both split their object into cached partitions still share those partitions' files: not tested here.)

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler=$project_root/$compiler
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo "build concurrent cached: x86-64 Linux only, skipped"; exit 0; }
cases="$project_root/tests/cases/build-killed"
work="$project_root/build/build-concurrent-cached"
rm -rf "$work"
mkdir -p "$work/out" "$work/cache" "$work/shims"
cd "$work"
held=
cleanup() { [[ -z $held ]] || { touch go; wait "$held" || true; }; }
trap cleanup EXIT
fail() {
    echo "build concurrent cached: $1" >&2
    exit 1
}

# The link through clang: says it is there, then waits for `go`.
real_clang=$(command -v clang) || fail "no clang"
cat > shims/clang <<'CLANG'
#!/usr/bin/env bash
set -euo pipefail
output=
previous=
for argument in "$@"; do
    [[ $previous != -o ]] || output=$argument
    previous=$argument
done
case $output in
    out/app | out/app.tmp.*)
        case $output in *.o | *.o.tmp.*) ;; *)
            if [[ ! -e $ABLA_CONCURRENT_TEST/ready ]]; then
                printf '%s\n' "$output" > "$ABLA_CONCURRENT_TEST/ready.tmp"
                mv "$ABLA_CONCURRENT_TEST/ready.tmp" "$ABLA_CONCURRENT_TEST/ready"
                while [[ ! -e $ABLA_CONCURRENT_TEST/go ]]; do sleep 0.02; done
            fi ;;
        esac ;;
esac
exec "$ABLA_CONCURRENT_TEST_CLANG" "$@"
CLANG
chmod +x shims/clang
build() { # program
    "$compiler" build "$cases/$1.ab" -o out/app --cache-dir "$work/cache"
}

# The first program alone, for comparison.
build one > alone.log 2>&1 || fail "one.ab alone: $(cat alone.log)"
cp out/app one.usual
rm -rf out cache
mkdir out cache

env "PATH=$work/shims:$PATH" ABLA_LINK_DIRECT=0 "ABLA_CONCURRENT_TEST=$work" "ABLA_CONCURRENT_TEST_CLANG=$real_clang" \
    "$compiler" build "$cases/one.ab" -o out/app --cache-dir "$work/cache" > held.log 2>&1 &
held=$!
deadline=$((SECONDS + 600))
while [[ ! -e ready ]] && kill -0 "$held" 2> /dev/null && ((SECONDS < deadline)); do sleep 0.02; done
[[ -e ready ]] || fail "the first build never reached its link: $(cat held.log)"
build two > second.log 2>&1 || fail "the second build failed: $(cat second.log)"
first=$held
touch go
held=
first_status=0
wait "$first" || first_status=$?

[[ $first_status == 0 ]] || fail "the held build failed after another build of its output ran: $(cat held.log)"
cmp -s out/app one.usual || fail "the held build published a program that isn't its own"
[[ -z $(compgen -G "out/app.tmp.*") ]] || fail "temporaries left: $(compgen -G "out/app.tmp.*")"
echo "build concurrent cached: two cached release builds of one output share no intermediate file"
