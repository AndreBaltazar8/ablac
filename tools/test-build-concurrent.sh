#!/usr/bin/env bash
set -euo pipefail
# Two builds of one output at once share no intermediate file: each makes everything in a directory of its own
# (`<output>.tmp.<pid>.<n>`) and renames what it publishes into place. One build is held just before its link while
# another of the same output, of a different program, runs from start to end: both succeed, each published file is
# that of the build that published last, and nothing is left. A build that fails leaves the published artifact as it
# was (only its own .ll and .o are beside it). A build removes another's directory only when its process has gone and nothing holds its lock: a process id
# that can't be seen (another pid namespace) is not enough. Then both builds really run at once.

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler=$project_root/$compiler
cases="$project_root/tests/cases/build-killed"
work="$project_root/build/build-concurrent"
rm -rf "$work"
mkdir -p "$work/out" "$work/sets" "$work/shims"
cd "$work"
held=
cleanup() { [[ -z $held ]] || { touch go; wait "$held" || true; }; }
trap cleanup EXIT
fail() {
    echo "build concurrent: $1" >&2
    exit 1
}
build() { # program option...
    local program=$1
    shift
    "$compiler" build "$cases/$program.ab" -o out/app --no-cache "$@"
}
temporaries() { compgen -G "out/*.tmp.*" || compgen -G "out/*.publish.*" || true; }
# The published files are exactly those that program's build alone gives.
same_set() { # set
    diff -r ${2:+-x app.ll -x app.o} "sets/$1" out > differ.log 2>&1
}

# The link through clang: says it is there (its output's path in `ready`), then waits for `go`, or fails at once.
real_clang=$(command -v clang)
if [[ $(uname -s) == Darwin && -n ${ABLA_MACOS_CLANG:-} ]]; then real_clang=$ABLA_MACOS_CLANG; fi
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
            [[ ${ABLA_CONCURRENT_TEST_FAIL:-} != 1 ]] || exit 1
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
linking=(env "PATH=$work/shims:$PATH" ABLA_LINK_DIRECT=0 "ABLA_CONCURRENT_TEST=$work"
    "ABLA_CONCURRENT_TEST_CLANG=$real_clang" "ABLA_MACOS_CLANG=$work/shims/clang")

# Each program's published files, built alone: sets/<program> (through clang, as the held build is; out is one's) and
# the program as a usual build links it, sets/<program>.usual.
references() { # option...
    local program
    rm -rf out sets ready go
    mkdir sets
    touch ready
    for program in two one; do
        rm -rf out
        mkdir out
        build "$program" "$@" > alone.log 2>&1 || fail "$program.ab alone ($*): $(cat alone.log)"
        cp out/app "sets/$program.usual"
        rm -rf out
        mkdir out
        "${linking[@]}" "$compiler" build "$cases/$program.ab" -o out/app --no-cache "$@" > alone.log 2>&1 ||
            fail "$program.ab alone ($*): $(cat alone.log)"
        cp -R out "sets/$program"
    done
    rm ready
}
# Starts a build of one.ab and returns once it is about to link.
hold_first() { # option...
    "${linking[@]}" "$compiler" build "$cases/one.ab" -o out/app --no-cache "$@" > held.log 2>&1 &
    held=$!
    # A hang guard, not a budget.
    local deadline=$((SECONDS + 600))
    while [[ ! -e ready ]] && kill -0 "$held" 2> /dev/null && ((SECONDS < deadline)); do sleep 0.02; done
    [[ -e ready ]] || fail "the first build never reached its link ($*): $(cat held.log)"
}
second_build() { # option...
    build two "$@" > second.log 2>&1 || fail "the second build failed beside the first ($*): $(cat second.log)"
    run_app
    [[ $status == 2 ]] || fail "after the second build the program exited $status ($*)"
}
finish_first() { # option...
    local first=$held
    touch go
    held=
    wait "$first" || fail "the first build failed after the second ended ($*): $(cat held.log)"
    rm ready go
}
run_app() {
    set +e
    out/app
    status=$?
    set -e
}

round() { # option...
    references "$@"

    # What the builds give: one that is about to link while another of the same output runs whole links its own files.
    hold_first "$@"
    second_build "$@"
    finish_first "$@"
    same_set one || fail "the first build published last, but not only its own files ($*): $(cat differ.log)"
    [[ -z $(temporaries) ]] || fail "the first build left $(temporaries) ($*)"

    # A failed build changes no artifact: it leaves its own module and object (app.ll, app.o) beside the output, as builds did before they had a
    # directory of their own, for reading and a later link.
    ABLA_CONCURRENT_TEST_FAIL=1 "${linking[@]}" "$compiler" build "$cases/two.ab" -o out/app --no-cache "$@" \
        > failed.log 2>&1 && fail "a build whose link fails succeeded ($*)"
    same_set one failed || fail "a failed build changed what was published ($*): $(cat differ.log)"

    # Both at once.
    local first second
    build one "$@" > first.log 2>&1 &
    first=$!
    build two "$@" > second.log 2>&1 &
    second=$!
    wait "$first" || fail "the first of two builds at once failed ($*): $(cat first.log)"
    wait "$second" || fail "the second of two builds at once failed ($*): $(cat second.log)"
    cmp -s out/app sets/one.usual || cmp -s out/app sets/two.usual ||
        fail "after two builds at once the program is neither build's ($*)"
    run_app
    [[ $status == 1 || $status == 2 ]] || fail "after two builds at once the program exited $status ($*)"
    [[ -z $(temporaries) ]] || fail "two builds at once left $(temporaries) ($*)"
}

# Whose directory a build removes.
cleanup_round() {
    references
    hold_first
    # All the build has made so far is in its own directory.
    local directory
    directory=$(dirname "$(cat ready)")
    case $directory in out/app.tmp.*.*) ;; *) fail "the first build links in $directory" ;; esac
    [[ $(temporaries) == "$directory" ]] || fail "the first build has files outside $directory: $(temporaries)"
    # Three directories with ids no process has: one held (it is the same lock file), one whose lock is free, one
    # stopped before it had a lock.
    mkdir out/app.tmp.999999997.0 out/app.tmp.999999998.0 out/app.tmp.999999999.0
    ln "$directory/.lock" out/app.tmp.999999997.0/.lock
    touch out/app.tmp.999999997.0/app.o out/app.tmp.999999998.0/.lock out/app.tmp.999999998.0/app.o
    second_build
    [[ -d $directory && -e out/app.tmp.999999997.0/app.o ]] || fail "a build removed a directory whose lock is held"
    [[ ! -e out/app.tmp.999999998.0 && ! -e out/app.tmp.999999999.0 ]] ||
        fail "what stopped builds left is still there: $(temporaries)"
    finish_first
    [[ ! -e $directory ]] || fail "the first build left its directory"
    # Free now: the next build removes it.
    build one > second.log 2>&1 || fail "the build after both failed: $(cat second.log)"
    [[ -z $(temporaries) ]] || fail "a directory is left once nothing holds its lock: $(temporaries)"
}

round
round --sidecar
round --fast
round --fast --sidecar
cleanup_round
echo "build concurrent: builds of one output share no intermediate file, and remove only what stopped builds left"
