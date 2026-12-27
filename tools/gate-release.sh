#!/usr/bin/env bash
# The release gate for one worktree: tools/gate.sh --release (stages 1-3 from the pinned bootstrap compiler with stage 3 built whole,
# make self-rebuild, the offline Linux package check, the FULL suite, the reproducible-elsewhere check). See tools/gate.sh for the slots, the log and the options.
#
#   tools/gate-release.sh <worktree> [slot] [--dry-run]
#
# Linux x86-64: provision the local builder once outside the gate:
#   docker build -f .github/llvm-portable.Dockerfile -t abla-llvm-portable-build .github
# tools/gate-linux-package.sh --preflight lists any missing offline inputs.
# A negative control after stage 2, in the slot's nix-shell:
#   tools/gate-linux-package.sh --control 24-31   # must fail with "portable LLVM lacks abla-release-plan.so"
exec "$(dirname -- "${BASH_SOURCE[0]}")/gate.sh" --release "$@"
