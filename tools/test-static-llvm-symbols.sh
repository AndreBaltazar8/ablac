#!/usr/bin/env bash
# src/static_llvm_symbols.ab names every LLVM C API function the sources declare extern:"c" (tools/gen-static-llvm-symbols.sh): the
# static compiler's dlsym answers exactly those, so compile-time code calling one that a later change declares is not left unresolved.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
"$root/tools/gen-static-llvm-symbols.sh" --check
