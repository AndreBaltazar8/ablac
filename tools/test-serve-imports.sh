#!/usr/bin/env bash
# Each generation's import warnings must agree with a fresh process, even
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
check_generation() {
    local expression=$1
    printf 'import "dep.ab"\nimport "relay.ab"\n%s\nfun main: int = relay() + %s\n' "${2:-}" "$expression" > next
    mv next main.ab
    if [[ -z $server ]]; then
        setsid env ABLA_CACHE_DIR="$work/watch" "$compiler" serve main.ab >stdout 2>log &
        server=$!
    fi
    ((++generation))
    for ((attempt=0; attempt<1200; ++attempt)); do
        [[ -f log ]] || { sleep 0.1; continue; }
        if grep -q "^reloaded generation $generation;" log; then break; fi
        if ! kill -0 "$server" 2>/dev/null || grep -q '^reload rejected' log; then cat log >&2; exit 1; fi
        sleep 0.1
    done
    grep -q "^reloaded generation $generation;" log || { cat log >&2; exit 1; }
    tail -n "+$first" log | sed '/^reloaded generation /d' > watched
    first=$(( $(wc -l <log) + 1 ))
    ABLA_CACHE_DIR="$work/fresh-$generation" ABLA_FAST_PRUNE=0 "$compiler" build --fast --offline main.ab -o fresh 2>expected
    diff -u expected watched
    cmp fresh build/.abla-serve-*-"$((generation-1))"
}

check_generation 'value()'
test ! -s watched
check_generation '1'
grep -F 'warning[W_UNUSED_IMPORT]' watched | grep -q 'dep.ab'
check_generation 'value() + 2'
test ! -s watched
check_generation 'value() + choose()' 'import "chooser.ab"'
check_generation 'value() + pick("text")' "$both"
echo 'serve import warnings agree with a fresh build'
