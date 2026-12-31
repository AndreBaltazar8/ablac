#!/usr/bin/env bash
# `ablac run` compiles the program in process with the --o1 IR pipeline (--fast:
# the fast one; --jit names the default) and calls it there; `run --built`
# builds the entry through the build cache and execs it. Either way the program
# gets its arguments, the caller's environment, working directory and standard
# input, and its exit status. A second --built run reuses the cached object,
# and --built --fast keeps a cache entry of its own.
set -euo pipefail
# (These checks read the default cache, build/.abla-cache under the working directory.)
unset ABLA_CACHE_DIR

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler != */* || $compiler == /* ]] || compiler=$PWD/$compiler
# The checks count entries in the build cache (build/.abla-cache under the
# working directory), so the test runs in a directory of its own, named like
# the project, with copies of its two programs: no other build shares the cache.
work="$project_root/build/run-built-test/${project_root##*/}"
rm -rf -- "$work"
mkdir -p "$work/tests/cases/modules"
cp "$project_root/tests/cases/modules/run-built.ab" \
    "$project_root/tests/cases/modules/main-unannotated.ab" \
    "$project_root/tests/cases/modules/run-exit-two.ab" \
    "$work/tests/cases/modules/"
export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
cd "$work"
source=tests/cases/modules/run-built.ab
# A positional argument before -- is a usage error. Give the correction first.
status=0
"$compiler" run "$source" sales.csv > /dev/null 2> misplaced.err || status=$?
[[ $status == 2 && $(head -1 misplaced.err) == "help: put \`--\` before program arguments, for example \`ablac run $source -- sales.csv\`" &&
   $(sed -n '2p' misplaced.err) == usage:* ]] || { cat misplaced.err >&2; exit 1; }

# A mistaken program switch is diagnosed without printing its value,
# following arguments or the full compiler usage.
cp "$source" main.ab
cp main.ab args.ab
status=0
"$compiler" run --fast args.ab --max 3 >out 2>err || status=$?
[[ $status == 2 && ! -s out && $(wc -l <err) == 2 && $(head -1 err) == 'help: start with `ablac run --fast args.ab -- --max` '* ]] || { cat err >&2; exit 1; }
rm args.ab
for entry in main.ab '--project .'; do
    for option in -n --help --key=private; do
        status=0
        # shellcheck disable=SC2086
        "$compiler" run $entry --fast "$option" 2 private >out 2>err || status=$?
        printf 'help: start with `ablac run --fast %s -- %s` and keep any values and remaining arguments.\nunknown `ablac run` option `%s`.\n' "$entry" "${option%%=*}" "${option%%=*}" >expected
        [[ $status == 2 && ! -s out ]] && cmp expected err || { cat err >&2; exit 1; }
    done
done
status=0
"$compiler" run main.ab -- -n 2 Ana </dev/null >out 2>err || status=$?
[[ $status == 42 && ! -s err ]] || { cat err >&2; exit 1; }
printf 'argument -n\nargument 2\nargument Ana\n' >expected
head -3 out | cmp expected -
rm main.ab

# A lone option can be a file name. Only suggest the missing directory
# when that exact spelling fails source lookup.
(
    mkdir operands
    cd operands
    for name in --project --cache-dir ./--project --unknown; do
        printf 'error[E_SOURCE_NOT_FOUND]: no such file: %s\n' "$name" > expected.err
        case "$name" in
            --project) echo 'help: --project requires a directory, for example `ablac run --project .`' >> expected.err ;;
            --cache-dir) echo 'help: --cache-dir requires a directory, for example `ablac run --cache-dir .cache main.ab`' >> expected.err ;;
        esac
        status=0
        "$compiler" run "$name" > /dev/null 2> actual.err || status=$?
        [[ $status == 1 ]] && diff -u expected.err actual.err || exit 1
    done
    for name in --project --cache-dir; do
        echo 'fun main: int = 41' > "./$name"
        status=0
        "$compiler" run "$name" > /dev/null 2> actual.err || status=$?
        [[ $status == 41 && ! -s actual.err ]] || { cat actual.err >&2; exit 1; }
    done
)

# A valid invocation can also fail before compilation, with exit 1. Its specific
# diagnostic should stand alone, without the command-line synopsis.
project_error() {
    local message=$1 rc=0
    shift
    "$compiler" run "$@" > /dev/null 2> project.err || rc=$?
    if [[ $rc != 1 ]] || ! grep -Fq "$message" project.err || grep -q '^usage:' project.err; then
        cat project.err >&2
        exit 1
    fi
}
(
    mkdir project
    cd project
    project_error 'missing package manifest'
    printf 'name = "app"\nentry = "main.ab"\n' > abla.toml
    project_error 'package entry does not exist' --project .
    printf 'import gitImportSource("dep", "/some path", "branch", "main")\nfun main: int = 0\n' > main.ab
    project_error 'E_IMPORT_PROVIDER_DESCRIPTOR' --project . --offline
)

executable=build/.abla-run/tests_cases_modules_run-built.ab
expected=$'argument a\nargument b c\nenvironment probe\ndirectory '"${project_root##*/}"$'\ninput line'

check() {
    set +e
    output=$(printf 'line\n' |
        ABLA_RUN_PROBE=probe "$compiler" run "$@" "$source" -- a "b c")
    status=$?
    set -e
    [[ $status -eq 42 && $output == "$expected" ]] || {
        printf 'run %s: exit %s, output:\n%s\n' "$*" "$status" "$output" >&2
        exit 1
    }
}

entries() {
    find build/.abla-cache -name "*-$1-*.source" 2>/dev/null | sort
}

rm -f "$executable"
# In process: nothing is built.
check
check --fast
check --jit
[[ ! -e $executable ]] || exit 1
# Built and exec'd.
check --built
[[ -x $executable ]] || exit 1
before=$(entries inprocess-o1)
[[ -n $before ]] || exit 1
check --built
[[ $(entries inprocess-o1) == "$before" ]] || exit 1
check --built --fast
[[ -n $(entries inprocess-fast) ]] || exit 1
# Nothing staged is left behind.
[[ -z $(find build/.abla-run -name 'tests_cases_modules_run-built.ab.*') ]] || exit 1
# An unannotated main exits 0 either way.
"$compiler" run tests/cases/modules/main-unannotated.ab > /dev/null
"$compiler" run --built tests/cases/modules/main-unannotated.ab > /dev/null
# A program that exits 2 exits 2, and ablac prints no usage: the status is the program's, not a command line ablac refused.
for mode in "" --built; do
    set +e
    "$compiler" run $mode tests/cases/modules/run-exit-two.ab > /dev/null 2> "$work/exit-two.err"
    status=$?
    set -e
    [[ $status -eq 2 ]] || { printf 'run %s: a program exiting 2 gave %s\n' "$mode" "$status" >&2; exit 1; }
    ! grep -q '^usage:' "$work/exit-two.err" || { printf 'run %s: a program exiting 2 printed the usage\n' "$mode" >&2; exit 1; }
done
echo "run: in process (--o1, --fast) and built (cached, exec'd), with arguments, environment, directory, input and exit status (2 too)"
