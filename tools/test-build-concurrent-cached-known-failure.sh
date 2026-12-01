#!/usr/bin/env bash
set -euo pipefail
# A KNOWN FAILURE, kept out of the suite's default list: two cached release builds of one hosted x86-64 Linux output
# still share their intermediate files (SHARED-BUILD-INPUTS). A build that may partition its object keeps the old
# layout beside the output (bootstrapBuildCannotPartition in src/toolchain.ab), and a cached release build may, so
# the second build of the output removes or replaces the files the first is about to link.
# One build is held just before its link while another of the same output, of a different program, runs from start to
# end; then the first goes on. Exit status:
#   0  the known failure still shows: the first build failed, or published something that isn't its own
#   1  it no longer shows: both builds succeeded and the output is the first program. The bug may be fixed: make this
#      an ordinary test (tools/test-build-concurrent.sh) and add it to the suite
#   2  the test itself couldn't run
# The --no-cache form of the same check passes: tools/test-build-concurrent.sh. Listed in tools/tests-outside-suite.txt.

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler=$project_root/$compiler
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo "build concurrent cached: x86-64 Linux only" >&2; exit 2; }
cases="$project_root/tests/cases/build-killed"
work="$project_root/build/build-concurrent-cached"
rm -rf "$work"
mkdir -p "$work/out" "$work/cache" "$work/shims"
cd "$work"
held=
cleanup() { [[ -z $held ]] || { touch go; wait "$held" || true; }; }
trap cleanup EXIT
setup() {
    echo "build concurrent cached: $1" >&2
    exit 2
}

# The link through clang: says it is there, then waits for `go`.
real_clang=$(command -v clang) || setup "no clang"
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
build one > alone.log 2>&1 || setup "one.ab alone: $(cat alone.log)"
cp out/app one.usual
rm -rf out cache
mkdir out cache

env "PATH=$work/shims:$PATH" ABLA_LINK_DIRECT=0 "ABLA_CONCURRENT_TEST=$work" "ABLA_CONCURRENT_TEST_CLANG=$real_clang" \
    "$compiler" build "$cases/one.ab" -o out/app --cache-dir "$work/cache" > held.log 2>&1 &
held=$!
deadline=$((SECONDS + 600))
while [[ ! -e ready ]] && kill -0 "$held" 2> /dev/null && ((SECONDS < deadline)); do sleep 0.02; done
[[ -e ready ]] || setup "the first build never reached its link: $(cat held.log)"
build two > second.log 2>&1 || setup "the second build failed: $(cat second.log)"
first=$held
touch go
held=
first_status=0
wait "$first" || first_status=$?

if [[ $first_status != 0 ]]; then
    echo "build concurrent cached: known failure still shows: the held build failed after another build of its output ran"
    exit 0
fi
if ! cmp -s out/app one.usual; then
    echo "build concurrent cached: known failure still shows: the held build published a program that isn't its own"
    exit 0
fi
echo "build concurrent cached: no longer fails: cached release builds of one output didn't overwrite each other." >&2
echo "SHARED-BUILD-INPUTS may be fixed for this route: make this an ordinary test." >&2
exit 1
