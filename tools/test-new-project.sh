#!/usr/bin/env bash
set -euo pipefail
absolute() {
    printf '%s/%s\n' "$(cd -- "$(dirname -- "$1")" && pwd)" "$(basename -- "$1")"
}
compiler=$(absolute "${1:-build/ablac}")
# A second compiler can verify the workflow’s pinned release against the generated sources.
builder=$(absolute "${2:-${1:-build/ablac}}")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"

"$compiler" new hello-app
"$compiler" new --github ci-app >app.out
"$compiler" new --lib hello-lib --github >lib.out
grep -Fx '  cd ci-app' app.out
grep -Fx '  ablac run' app.out
grep -Fx '  ablac run examples/hello.ab' lib.out
grep -Fx '  ablac test tests' lib.out
grep -F '.github/workflows/ci.yml' lib.out
"$compiler" new --github --lib both
diff -r hello-lib/src both/src
cmp hello-lib/.github/workflows/ci.yml both/.github/workflows/ci.yml
for bad in '--lib' '--bogus bad' '--lib --lib bad' '--github bad --github' 'bad other'; do
    status=0
    "$compiler" new $bad >out 2>err || status=$?
    [[ $status == 2 && ! -s out && ! -e bad && ! -e ./--bogus ]]
    grep -F 'usage: ablac new' err
done
[[ ! -e hello-app/.github ]]
for project in hello-app hello-lib; do
    grep -Fx "name = \"$project\"" "$project/abla.toml"
    test -s "$project/.gitignore"
    grep -Fx 'ablac test tests' "$project/README.md"
    test -s "$project/tests/greeting.test.ab"
    grep -F "/docs/library-author.md)" "$project/README.md"
done
grep -Fx 'entry = "src/main.ab"' hello-app/abla.toml
grep -Fx 'entry = "src/lib.ab"' hello-lib/abla.toml
# The library's entry is an index over its modules, and the library still builds and tests through it.
grep -Fx 'export import "greeting.ab"' hello-lib/src/lib.ab
grep -Fx 'import "../src/lib.ab"' hello-lib/tests/greeting.test.ab
grep -Fx 'fun libraryGreeting(): string = "Hello, Abla!"' hello-lib/src/greeting.ab
grep -F 'AndreBaltazar8/setup-abla@v1' hello-lib/.github/workflows/ci.yml
compiler_version=$("$compiler" --version)
grep -Fx "          version: '${compiler_version#ablac }'" hello-lib/.github/workflows/ci.yml
grep -Fx '      - run: ablac build --project . --emit object -o build/lib.o' hello-lib/.github/workflows/ci.yml
for project in ci-app hello-lib; do
    (
        cd "$project"
        "$compiler" fmt --check .
        grep -Fx '      - run: ablac test tests' .github/workflows/ci.yml
        echo 'fun main: int = 1' >tests/second.test.ab
        if "$builder" test tests >out 2>&1; then exit 1; fi
        grep -F 'FAIL tests/second.test.ab (exit 1)' out
        rm tests/second.test.ab
    )
done
(
    cd hello-lib
    grep -Fx '      - run: ablac run examples/hello.ab' .github/workflows/ci.yml
    mv examples/hello.ab hello.saved
    echo 'fun main: int = missingGreeting()' >examples/hello.ab
    if "$builder" run examples/hello.ab >out 2>&1; then exit 1; fi
    grep -F 'missingGreeting' out
    mv hello.saved examples/hello.ab
)

(
    cd hello-app
    "$builder" build --project .
    [[ $(build/hello-app) == 'Hello, Abla!' ]]
    [[ $("$builder" run --project .) == 'Hello, Abla!' ]]
    "$builder" test tests/greeting.test.ab
)
(
    cd hello-lib
    "$builder" build --project . --emit object -o build/lib.o
    test -s build/lib.o
    [[ $("$builder" run examples/hello.ab) == 'Hello, Abla!' ]]
    "$builder" test tests/greeting.test.ab
)

# Nested tests are not silently included, and the hint covers just the missed directories.
(
    mkdir -p suite/{.hidden,build,vendor/pkg,"sub group"/deep}
    for dir in suite/.hidden suite/build suite/vendor/pkg "suite/sub group/deep"; do
        echo 'fun main: int = 1' >"$dir/bad.test.ab"
    done
    ln -s .. suite/link
    status=0
    "$compiler" test suite >out 2>err || status=$?
    [[ $status == 2 ]]
    grep -Fx "  ablac test 'suite/sub group/deep'" err
    echo 'fun main: int = 0' >suite/ok.test.ab
    "$compiler" test suite >out 2>err
    grep -Fx "  ablac test 'suite/sub group/deep'" err
    grep -Fx '1 passed, 0 failed' out
    status=0
    "$compiler" test suite "suite/sub group/deep" >out 2>err || status=$?
    [[ $status == 1 ]]
    grep -Fx '1 passed, 1 failed' out
    if grep 'Run nested tests' err; then exit 1; fi
)

# A shell glob works for both scaffolds. Bare test points there without the full usage.
(
    cd hello-lib
    status=0
    "$compiler" test >out 2>err || status=$?
    [[ $status == 2 ]]
    grep -F 'ablac test tests' err
    if grep -F 'usage: ablac build' err; then exit 1; fi
    "$builder" test tests/*.ab
)

# A directory runs the scaffold and reports skipped checks once per file.
(
    cd hello-app
    cp tests/greeting.test.ab tests/legacy.ab
    echo 'fun main: int = 1' >tests/another.ab
    cat > tests/helper.ab <<'AB'
import "abla/test"
// fun main { expect(false) }
fun helper(): string = "fun main"
fun check() { expect(false) }
class Helper { fun main(): int = 0 }
AB
    "$compiler" test --fast tests >out 2>err
    grep -Fx 'PASS tests/greeting.test.ab' out
    grep -Fx '1 passed, 0 failed' out
    grep -F 'skipped 2 .ab files with fun main' err
    if grep -F 'helper.ab' err; then exit 1; fi
    grep -F 'names ending in test.ab' err
    grep -Fx '  tests/another.ab' err
    grep -Fx '  tests/legacy.ab' err
    "$compiler" test --fast tests ./tests/legacy.ab >out 2>err
    grep -Fx '2 passed, 0 failed' out
    grep -F 'skipped 1 .ab file with fun main' err
    mv tests/greeting.test.ab tests/greeting.ab
    status=0
    "$compiler" test tests >out 2>err || status=$?
    [[ $status == 2 ]]
    grep -F 'skipped 3 .ab files with fun main' err
    grep -F 'greeting.test.ab in the selected directory' err
    [[ $(grep -c 'names ending in test.ab' err) == 1 ]]
    for i in {1..9}; do cp tests/legacy.ab "tests/copy$i.ab"; done
    status=0
    "$compiler" test tests ./tests >out 2>err || status=$?
    [[ $status == 2 && $(grep -c '^  tests/.*\.ab$' err) == 5 ]]
    grep -Fx '  ... and 7 more' err
    mv tests/greeting.ab tests/greeting.test.ab
    cp tests/greeting.test.ab tests/-dash.ab
    (cd tests && {
        status=0
        "$compiler" test -dash.ab >out 2>err || status=$?
        [[ $status == 2 ]]
        grep -F './-dash.ab' err
        "$compiler" test --fast ./-dash.ab >out
        grep -Fx '1 passed, 0 failed' out
    })
)

# Follow the author checklist with a local tag. Both greetings must resolve.
export ABLA_PACKAGE_CACHE="$work/cache" GIT_ALLOW_PROTOCOL=file
git -C hello-lib init -q
git -C hello-lib add abla.toml src
git -C hello-lib -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
git -C hello-lib tag v0.1.0
(
    cd hello-app
    {
        printf 'import gitImportSource("hello-lib", "file://%s/hello-lib", "tag", "v0.1.0")\n' "$work"
        sed '/println(greeting())/a\    println(libraryGreeting())' src/main.ab
    } > combined.ab
    mv combined.ab src/main.ab
    "$builder" package update
    "$builder" build --project . --offline
    [[ $(build/hello-app) == $'Hello, Abla!\nHello, Abla!' ]]
)


# Parse the entire command before preparing locked packages or running tests.
(
    cd hello-app
    cat > tests/offline.test.ab <<'AB'
import "abla/io"
import "package/hello-lib"
fun main { println(libraryGreeting()) }
AB
    export ABLA_PACKAGE_CACHE="$work/empty"
    rm -rf .abla
    status=0
    "$compiler" test --offline tests/offline.test.ab tests/greeting.ab >out 2>err || status=$?
    [[ $status == 2 && ! -s out && ! -e .abla/packages/hello-lib ]]
    grep -F "test path 'tests/greeting.ab'" err
    grep -F "tests/greeting.test.ab" err
    if grep -F 'E_PACKAGE' err; then exit 1; fi
    for option in --offlne -z --cache-dir; do
        status=0
        "$compiler" test tests/offline.test.ab "$option" >out 2>err || status=$?
        [[ $status == 2 && ! -s out && ! -e .abla/packages/hello-lib ]]
        grep -F 'usage: ablac test' err
        if grep -F 'usage: ablac build' err; then exit 1; fi
        grep -F -- "$option" err
    done
    if "$compiler" test tests/offline.test.ab --offline >out 2>err; then exit 1; fi
    grep -F 'E_PACKAGE_OFFLINE_MISS' err
    [[ ! -s out && ! -e .abla/packages/hello-lib ]]
    export ABLA_PACKAGE_CACHE="$work/cache"
    "$compiler" test --offline --fast tests/offline.test.ab >out
    grep -Fx 'Hello, Abla!' out
    grep -Fx '1 passed, 0 failed' out
)

cp hello-app/abla.toml before
mkdir existing
ln -s absent symlink
echo executable >hello
for occupied in hello hello-app existing symlink; do
    status=0
    "$compiler" new "$occupied" > out 2> err || status=$?
    [[ $status == 1 && ! -s out ]]
    grep -F "'$occupied' already exists" err
    grep -F 'Choose an unused name or run the command in another folder.' err
done
grep -Fx executable hello
cmp before hello-app/abla.toml
[[ -z $(ls -A existing) && -L symlink && ! -e absent ]]
if "$compiler" new './bad' > out 2> err; then exit 1; fi
grep -F 'E_NEW_PROJECT_NAME' err
if "$compiler" new bad-option --bogus > out 2> err; then exit 1; fi
grep -F 'usage: ablac new' err
[[ ! -e bad-option && ! -e bad ]]
shopt -s nullglob
stages=(.ablac-new-*)
[[ ${#stages[@]} -eq 0 ]]
