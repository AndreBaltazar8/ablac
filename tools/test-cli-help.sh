#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
for flag in --help -h help; do
    "$compiler" "$flag" >out 2>err
    test ! -s err
    grep '^usage: ablac build ' out >/dev/null
    grep '^       targets: ' out >/dev/null
done
for flag in -h --help; do
    for cmd in build check new test run repl serve fix fix-imports fmt symbolize analyze --emit-llvm doc package; do
        "$compiler" "$cmd" "$flag" >out 2>err
        test ! -s err
        grep "^usage: ablac $cmd " out >/dev/null
        if grep '^       ablac ' out | grep -v "^       ablac $cmd "; then exit 1; fi
    done
    "$compiler" test "$flag" | grep -F 'direct children' >/dev/null
    for cmd in add search info outdated update vendor install; do
        "$compiler" package "$cmd" "$flag" >out 2>err
        test ! -s err
        grep "^usage: ablac package $cmd " out >/dev/null
        test "$(wc -l <out)" = 1
    done
done
"$compiler" --diagnostic-format=legacy fix --help | grep 'incomplete' >/dev/null
"$compiler" run --help | grep -F 'Watching ends when it exits' >/dev/null
for flag in '' '--check'; do
    status=0
    "$compiler" fmt $flag >out 2>err || status=$?
    [[ $status == 2 && ! -s out ]]
    grep -F "ablac fmt ${flag:+$flag }." err >/dev/null
done
status=0
"$compiler" rename oldName newName >out 2>err || status=$?
[[ $status == 2 && ! -s out ]]
test "$(cat err)" = 'ablac has no rename command. Use Rename Symbol in your editor or the separate abla-refactor tool.'
status=0
"$compiler" rename-file >out 2>err || status=$?
[[ $status == 2 && ! -s out ]]
grep '^usage: ablac build ' err >/dev/null
status=0
"$compiler" nonsense --help >out 2>err || status=$?
test "$status" = 2 && test ! -s out || exit 1
grep 'usage: ablac build ' err >/dev/null
printf '%s\n' 'import "abla/io"' 'import "abla/process/arguments"' \
    'fun main { println(processArgument(0)) }' >./--help
"$compiler" run ./--help -- --help >out
grep -Fx -- --help out >/dev/null
"$compiler" build --help | grep -F -- --wasm-imports >/dev/null
for args in '--wasm-imports missing.ab' 'missing.ab --wasm-imports'; do
    status=0
    "$compiler" run $args >out 2>err || status=$?
    test "$status" = 2 && test ! -s out || exit 1
    grep -F 'ablac build <file.ab> --wasm-imports' err >/dev/null
done
"$compiler" run ./--help -- --wasm-imports >out
grep -Fx -- --wasm-imports out >/dev/null
for args in 'main.ab -o main.ll' '-o main.ll main.ab'; do
    status=0
    "$compiler" --emit-llvm $args >out 2>err || status=$?
    [[ $status == 2 && ! -s out && ! -e main.ll ]]
    grep -F 'ablac --emit-llvm src/main.ab > main.ll' err >/dev/null
done

# A directory in the source slot and a file in the project slot.
mkdir example
printf 'name = "example"\nentry = "main.ab"\n' >example/abla.toml
echo 'fun main {}' >example/main.ab
for cmd in build run; do
    status=0
    "$compiler" "$cmd" example >out 2>err || status=$?
    [[ $status == 1 && ! -s out ]]
    grep -F 'error[E_NO_MAIN]' err >/dev/null
    grep -F 'ablac build --project .' err >/dev/null
    if grep -F 'add `fun main`' err; then exit 1; fi
    status=0
    "$compiler" "$cmd" example/abla.toml >out 2>err || status=$?
    [[ $status == 1 && ! -s out ]]
    grep -F 'project manifest' err >/dev/null
    if grep -F 'put executable statements' err; then exit 1; fi
    for file in example/abla.toml example/main.ab; do
        status=0
        "$compiler" "$cmd" --project "$file" >out 2>err || status=$?
        [[ $status == 2 && ! -s out ]]
        grep -F 'project directory' err >/dev/null
        if grep -F 'create it' err; then exit 1; fi
    done
done
mkdir empty
status=0
"$compiler" build empty >out 2>err || status=$?
[[ $status == 1 && ! -s out ]]
grep -F 'source file' err >/dev/null
if grep -F 'ablac build --project .' err; then exit 1; fi
echo 'fun helper {}' >example/helper.ab
status=0
"$compiler" build example/helper.ab >out 2>err || status=$?
[[ $status == 1 && ! -s out ]]
grep -F 'add `fun main`' err >/dev/null

# A package name isn't a positional argument to a project-wide operation.
for cmd in update install vendor; do
    status=0
    "$compiler" package "$cmd" fees --project example >out 2>err || status=$?
    [[ $status == 2 && ! -s out ]]
    grep -F "usage: ablac package $cmd " err >/dev/null
    if grep -F 'usage: ablac build' err; then exit 1; fi
    if [[ $cmd == update ]]; then grep -F 'tag in the import' err >/dev/null; fi
done
status=0
"$compiler" package update --offline --project example >out 2>err || status=$?
[[ $status == 2 && ! -s out ]]
grep -F 'usage: ablac package update ' err >/dev/null
if grep -F 'tag in the import' err; then exit 1; fi

for flag in -w --write; do
    status=0
    "$compiler" fmt "$flag" example >out 2>err || status=$?
    [[ $status == 2 && ! -s out ]]
    grep -F 'formats files in place' err >/dev/null
done

status=0
"$compiler" test --project . >out 2>err || status=$?
[[ $status == 2 && ! -s out ]]
grep -F 'ablac test tests' err >/dev/null
echo 'CLI help passed'
