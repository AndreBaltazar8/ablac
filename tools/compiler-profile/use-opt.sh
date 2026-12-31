#!/usr/bin/env bash
# Private opt driver, only for the Linux x86-64 static compiler link.
set -euo pipefail
export LC_ALL=C
die() { echo "compiler profile: $*" >&2; exit 1; }
here=$(dirname "$(realpath "$0")")
work=${profile_work:?}
bin=${profile_bin:?}
# bootstrapPrepareSplitLlvm retries failed opt runs at O1. A failure must
# stay a failure, even if the second pipeline would produce a working tool.
# The arguments are bootstrapSplitLlvmArguments' for a bitcode input.
[[ $# == 6 && $1 == -preserve-bc-uselistorder=false && $2 == -passes=* && $3 == --discard-value-names &&
   $4 == *.preopt.bc && $5 == -o && $6 == *.prepartition.bc ]] || die "unexpected opt invocation: $*"
passes=${2#-passes=}
ABLA_LLVM_TOOLS=$bin "$here/derive.sh" "$4" "$work" "$passes"
# The gate's check stops here: this call is the compiler's own, and its
# profile applies. The full optimizer run belongs to the release build.
if [[ ${profile_check_only:-} == 1 ]]; then
    mv "$work/digests" "$work/accepted"
    exit 1
fi
# opt can diagnose discarded counts without returning failure.
status=0
"$bin/opt" --disable-vp --fatal-warnings --no-pgo-warn-mismatch=false \
    --no-pgo-warn-mismatch-comdat-weak=false "--pgo-test-profile-file=$work/current.profdata" \
    "$1" "-passes=pgo-instr-use,$passes" "${@:3}" 2>"$work/diagnostics" || status=$?
if ((status)) || [[ -s $work/diagnostics ]]; then
    cat "$work/diagnostics" >&2
    die 'profile use failed or emitted diagnostics'
fi
[[ -s $6 ]] || die 'missing optimized bitcode'
mv "$work/digests" "$work/proof"
