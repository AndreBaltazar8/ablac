#!/usr/bin/env bash
# The compiler raises its own stack limit: a deeply nested program builds
# under the default 8 MB soft limit without the build/ablac launcher. A
# program without `fun main` is named as such.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $compiler != /* ]]; then compiler="$project_root/$compiler"; fi
# The launcher raises the stack itself: test the compiler binary it runs.
payload=$compiler
if [[ -x $compiler.bin ]]; then payload=$compiler.bin; fi
output_directory="$project_root/build/compiler-stack"
mkdir -p "$output_directory"

(
    ulimit -S -s 8192
    "$payload" build "$project_root/tests/cases/modules/deep-nesting.ab" \
        -o "$output_directory/program" --no-cache
)
# The same build down the other path: ABLA_COMPILER_STACK_REEXEC=1 starts the compiler over with the raised limit,
# which it does where /proc/self/maps shows too little room below the stack or cannot be read.
(
    ulimit -S -s 8192
    ABLA_COMPILER_STACK_REEXEC=1 "$payload" build "$project_root/tests/cases/modules/deep-nesting.ab" \
        -o "$output_directory/program-reexec" --no-cache
)
"$output_directory/program-reexec" || [[ $? -eq 42 ]] || { echo "compiler stack: the re-executed build's program failed" >&2; exit 1; }
# The 2200 nested call arguments fit under the 2400-level parser limit and overflow a hard 8 MiB stack in
# type inference. Compiling the same program from an 8 MiB soft limit checks that both paths let the stack grow.
depth=2200
deep="$output_directory/deep-calls-$depth.ab"
{
    printf 'fun identity(value: int): int = value\nfun main: int = '
    for ((level = 0; level < depth; level++)); do printf 'identity('; done
    printf '42'
    for ((level = 0; level < depth; level++)); do printf ')'; done
    printf '\n'
} > "$deep"
if (ulimit -s 8192; "$payload" --emit-llvm "$deep" > /dev/null 2> "$output_directory/deep-held.err"); then
    echo "compiler stack: $depth nested calls compiled on a stack held to 8 MiB: the case no longer needs the raised limit" >&2; exit 1
fi
for path in in-place reexec; do
    switch=(); [[ $path == reexec ]] && switch=(ABLA_COMPILER_STACK_REEXEC=1)
    (ulimit -S -s 8192; env ${switch[@]+"${switch[@]}"} "$payload" --emit-llvm "$deep" > /dev/null 2> "$output_directory/deep-$path.err") ||
        { cat "$output_directory/deep-$path.err" >&2; echo "compiler stack: $depth nested calls did not compile from an 8 MiB soft limit ($path)" >&2; exit 1; }
done
# On Linux the limit is raised in place: the dynamic loader starts once (LD_DEBUG=statistics prints its startup time
# once a start), against twice down the re-exec path. (A statically linked compiler has no loader to count. ldd
# accepts a static PIE, so the test asks for a program interpreter instead.)
if [[ $(uname -s) == Linux ]] && LC_ALL=C readelf -l "$payload" 2>/dev/null | grep 'Requesting program interpreter' > /dev/null; then
    starts() { (ulimit -S -s 8192; env "$@" LD_DEBUG=statistics "$payload" --version 2>&1 >/dev/null | grep -c 'total startup time in dynamic loader') || true; }
    in_place=$(starts)
    again=$(starts ABLA_COMPILER_STACK_REEXEC=1)
    [[ $in_place -eq 1 && $again -eq 2 ]] ||
        { echo "compiler stack: loader starts in place $in_place (want 1), re-executed $again (want 2)" >&2; exit 1; }
fi
set +e
"$output_directory/program"
status=$?
"$compiler" build "$project_root/tests/cases/modules/invalid-no-main.ab" \
    -o "$output_directory/no-main" \
    > "$output_directory/no-main.out" 2> "$output_directory/no-main.err"
no_main=$?
set -e
[[ $status -eq 42 && $no_main -ne 0 ]] || exit 1
grep -q 'E_NO_MAIN' "$output_directory/no-main.err"
echo "compiler stack: deep nesting builds on an 8 MB soft limit, raised in place and re-executed; no main is named"
