#!/usr/bin/env bash
# The compiler's memory checkpoints (one per emitted function, src/backend/llvm/backend.ab; one per object partition,
# src/toolchain.ab) free what they allocated at their reset. Nothing older may then point into that memory: a string's
# flat copy made inside (#1306), a cache grown inside. With ABLA_MEMORY_RESET_POISON=1 every reset poisons what it frees
# and never reuses it (docs/debugging.md), so a stale read changes what the compiler writes. Each program here is built
# with and without it, and the objects must be the same bytes: kernel-cuda (#1306's zero constants, --fast and release),
# a program with parameter defaults (the defaults cache) and classes.
# Usage: tools/test-memory-reset-poison.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/memory-reset-poison
rm -rf "$out"
mkdir -p "$out"
fail() { echo "memory reset poison: $1" >&2; exit 1; }
built=0
# name, then the build's arguments
while read -r name arguments; do
    for poison in 0 1; do
        # shellcheck disable=SC2086
        ABLA_MEMORY_RESET_POISON=$poison "$compiler" build $arguments --emit object --no-cache -o "$out/$name.$poison.o" \
            > "$out/$name.$poison.log" 2>&1 || { tail -20 "$out/$name.$poison.log" >&2; fail "$name (poison $poison) did not build"; }
    done
    cmp -s "$out/$name.0.o" "$out/$name.1.o" || fail "$name: the object differs with ABLA_MEMORY_RESET_POISON=1 (a reset freed what something older still reads)"
    built=$((built + 1))
done <<'EOF'
kernel-cuda-fast --project tests/cases/kernel-cuda --fast
kernel-cuda-release --project tests/cases/kernel-cuda
classes tests/cases/modules/classes.ab --fast
EOF
echo "memory reset poison: $built builds write the same object with every reset poisoned"
