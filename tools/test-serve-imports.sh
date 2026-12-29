#!/usr/bin/env bash
# Match fresh diagnostics and executable bytes after body, import and dependency edits, even
# for a module served from the parse cache and an import used only by it.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$root/build"
work=$(mktemp -d "$root/build/serve-imports.XXXXXX")
server=
cleanup() {
    if [[ -n $server ]]; then
        kill -TERM -- "-$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
export ABLA_SYSROOT=$root
export ABLA_WARN_UNUSED_IMPORTS=1
# serve leaves out debug information, so the reference builds must too.
export ABLA_DEBUG=0
cd "$work"
mkdir build
echo 'fun value(): int = 42' > dep.ab
echo 'fun kept(): int = 3' > helper.ab
printf 'import "helper.ab"\nfun relay(): int = kept()\n' > relay.ab

generation=0
# The removed module contributes an imported overload set. Keep both
# providers but resolve the same spelling in a different module afterwards.
echo 'fun pick(x: int): int = x + 1' > left.ab
echo 'fun pick(x: string): int = x.size' > right.ab
both=$'import "left.ab"\nimport "right.ab"'
printf '%s\nfun choose(): int = pick(2)\n' "$both" > chooser.ab
first=1
echo 'fun extra(): int = 70' > other.ab
printf 'fun shown(): int = 1\nprivate fun hidden(): int = 2\n' > remote.ab
check_generation() {
    local expression=$1 imports=${2:-} declarations=${3:-} status=0
    if [[ $expression != dependency ]]; then
        printf 'import "dep.ab"\nimport "relay.ab"\nimport "abla/io"\n%s\n%s\nfun main: int = relay() + %s\n' \
            "$imports" "$declarations" "$expression" > next
        mv next main.ab
    fi
    if [[ -z $server ]]; then
        setsid env ABLA_CACHE_DIR="$work/watch" "$compiler" serve main.ab >stdout 2>log &
        server=$!
    fi
    ((++generation))
    local marker="^reloaded generation $generation;"
    if [[ ${4:-} == reject ]]; then marker='^reload rejected;'; fi
    for ((attempt=0; attempt<1200; ++attempt)); do
        [[ -f log ]] || { sleep 0.1; continue; }
        tail -n "+$first" log > current
        if grep -q "$marker" current; then break; fi
        if ! kill -0 "$server" 2>/dev/null || grep -q '^reload' current; then cat log >&2; exit 1; fi
        sleep 0.1
    done
    grep -q "$marker" current || { cat log >&2; exit 1; }
    sed '/^reloaded generation /d; /^reload rejected;/d' current > watched
    first=$(( $(wc -l <log) + 1 ))
    # serve builds fast without pruning the runtime. Isolate each reference build.
    ABLA_CACHE_DIR="$work/fresh-$generation" ABLA_FAST_PRUNE=0 \
        "$compiler" build --fast --offline main.ab -o fresh 2>expected || status=$?
    diff -u expected watched
    if [[ ${4:-} == reject ]]; then
        test "$status" -ne 0
    else
        test "$status" -eq 0
        cmp fresh build/.abla-serve-*-"$((generation-1))"
    fi
}

check_generation 'value()'
if grep -q "dep.ab" watched; then exit 1; fi
check_generation '1'
grep -F 'warning[W_UNUSED_IMPORT]' watched | grep 'dep.ab' >/dev/null
check_generation 'value() + 2'
if grep -q "dep.ab" watched; then exit 1; fi
check_generation 'more(value())' '' 'fun more(x: int): int = x + 1'
check_generation 'more(value(), 2)' '' 'fun more(x: int, y: int): int = x + y'
check_generation 'extra()' 'import "other.ab"'
check_generation 'value() + 5'
check_generation 'src.extra()' 'import "other.ab" as src'
check_generation 'src.extra()' 'import "other.ab" as src' 'fun extra(): int = 17'
check_generation 'value() + 8' '' 'class Pair(val first: int, val second: int)'
echo 'fun value(): int = 54' > next
mv next dep.ab
check_generation dependency
check_generation 'value() + 11' 'import "remote.ab" as r'
check_generation 'value() + 12' 'import contract "remote.ab" as r'
printf 'fun shown(): int = 3\nprivate fun hidden(): int = 4\n' > next
mv next remote.ab
check_generation dependency
check_generation 'value() + 14' 'import "remote.ab" as r'
for body in 15 16; do
    check_generation 'plain()' 'import "abla/compiler"' "fun plain(): int = 0
compile fun edit(): void {
    compiler.replaceFunctionBody(compiler.findFunction(\"plain\"), \"$body\")
    return
}
#compiler.transform(edit)"
done
check_generation 'value() + 17' '' 'fun unused(): int = "wrong"' reject
check_generation 'value() + 18'
check_generation 'value() + 19' '' 'fun unused(): int {
    val b = [1, 2]
    for (x in b) b.clear()
    1
}'
check_generation 'value()'
check_generation 'value() + choose()' 'import "chooser.ab"'
check_generation 'value() + pick("text")' "$both"
echo 'serve diagnostics and executables agree with fresh builds'
