#!/usr/bin/env bash
# `val name: T by lazy { body }` (decision #200, docs/design/by-lazy.md): each program in tests/cases/lazy, built with
# the compile-time interpreter and with the compile-time JIT, prints its `// output:` lines and exits with its
# `// exit:` status (0 when it names none).
# Usage: tools/test-lazy.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/lazy
rm -rf "$out"
mkdir -p "$out"
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
fail() { echo "lazy: $1" >&2; exit 1; }
count=0
for source in tests/cases/lazy/*.ab; do
    name=$(basename "$source" .ab)
    sed -n '/^\/\/ output:$/,$p' "$source" | sed -n 's|^// \(.*\)$|\1|p' | grep -v '^output:$' | grep -v '^exit: ' > "$out/$name.expected" || true
    expected_status=$(sed -n 's|^// exit: \([0-9]*\)$|\1|p' "$source")
    expected_status=${expected_status:-0}
    for mode in interp jit; do
        ABLA_COMPILE_EVAL=$mode "$compiler" build "$source" -o "$out/$name-$mode" --no-cache > "$out/$name-$mode.build" 2>&1 ||
            fail "$name ($mode) did not build: $(grep -m3 error "$out/$name-$mode.build")"
        set +e
        "$out/$name-$mode" > "$out/$name-$mode.out" 2> "$out/$name-$mode.err"
        status=$?
        set -e
        [[ $status == "$expected_status" ]] || fail "$name ($mode) exited $status, expected $expected_status: $(head -3 "$out/$name-$mode.err")"
        diff -u "$out/$name.expected" "$out/$name-$mode.out" > "$out/$name-$mode.diff" ||
            fail "$name ($mode) printed something else: $(cat "$out/$name-$mode.diff")"
        count=$((count + 1))
    done
done
# A body that names its own value is refused (the read can't run).
if "$compiler" build tests/cases/lazy-refused/self.ab -o "$out/self" --no-cache > "$out/self.build" 2>&1; then
    fail "lazy-refused/self built: a body that reads its own value must be refused"
fi
grep 'global.initialization-cycle:loop' "$out/self.build" > /dev/null ||
    fail "lazy-refused/self: not the initialization cycle: $(grep -m3 error "$out/self.build")"
count=$((count + 1))
# A thread may read a lazy value of a type no thread can change, and what its body reaches is the thread's code too.
for refused in thread-array:names thread-body:made; do
    name=${refused%%:*}
    if "$compiler" build "tests/cases/lazy-refused/$name.ab" -o "$out/$name" --no-cache > "$out/$name.build" 2>&1; then
        fail "lazy-refused/$name built: it must be refused as thread.shared-global:${refused#*:}"
    fi
    grep "thread.shared-global:${refused#*:}" "$out/$name.build" > /dev/null ||
        fail "lazy-refused/$name: not thread.shared-global:${refused#*:}: $(grep -m3 error "$out/$name.build")"
    count=$((count + 1))
done
grep 'read while its body was computing it' "$out/recursive-interp.err" > /dev/null ||
    fail "recursive: the panic doesn't say why: $(head -3 "$out/recursive-interp.err")"
echo "lazy: $count builds (tests/cases/lazy, interpreter and JIT compile-time tiers) print and exit as expected"
