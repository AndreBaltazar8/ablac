#!/usr/bin/env bash
# A failing program still counts once. A panic also names the binary and
# the first user frame (relative to the project even for generated bundles).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
out="$PWD/build/test-panic"
rm -rf "$out"
mkdir -p "$out/tests"
cd "$out"
unset ABLA_DEBUG
cat >stock.ab <<'AB'
fun pick(index: int): int {
    val numbers = [42]
    numbers[index]
}
AB
cat >tests/panic.test.ab <<'AB'
import "../stock.ab"
fun main: int = pick(1)
AB
echo 'fun main: int = 0' >tests/ok.test.ab
echo 'fun main: int = 101' >ordinary.ab

fails() {
    local status=0
    "$compiler" test "$@" >report 2>diagnostics || status=$?
    [[ $status == 1 && $(grep -c '^FAIL .* (exit 101)$' report) == 1 ]] ||
        { cat report diagnostics >&2; exit 1; }
}
panic() {
    fails "$@"
    grep -Fx 'panic: index 1 out of bounds for array of size 1' diagnostics >/dev/null
    local program
    program=$(sed -n 's/^test executable: //p' diagnostics)
    [[ -x $program ]] || { cat diagnostics >&2; exit 1; }
}
# Preserve run()'s signal status and stream all bytes, including those
# before the bounded suffix. Numbered records make order observable.
echo 'import "abla/sys/linux"
trusted fun main { linuxSyscall2(62, linuxProcessId(), 9) }' >signal.ab
status=0
"$compiler" test signal.ab >report 2>diagnostics || status=$?
[[ $status == 1 ]] && grep -Fx 'FAIL signal.ab (exit 137)' report >/dev/null ||
    { cat report diagnostics >&2; exit 1; }
echo 'import "abla/sys/linux/io"
fun main {
    for (i in 10000 until 30000) linuxPrintStandardError("$i:abc\n")
}' >stream.ab
"$compiler" test stream.ab >report 2>diagnostics
awk 'BEGIN { for (i=10000; i<30000; i++) print i ":abc" }' >expected
cmp expected diagnostics

fails ordinary.ab
if grep -F 'test executable:' diagnostics; then exit 1; fi
panic tests/panic.test.ab
grep -Fx '  rerun: ablac test tests/panic.test.ab --fast' diagnostics
if command -v llvm-symbolizer >/dev/null || [[ $(uname) == Darwin ]]; then
    panic tests --fast
    grep '^test executable: build/abla-test/bundle-' diagnostics
    grep '^  --> stock.ab:3' diagnostics || { cat diagnostics >&2; exit 1; }
    panic tests/panic.test.ab --fast
    grep '^  --> stock.ab:3' diagnostics || { cat diagnostics >&2; exit 1; }
fi
