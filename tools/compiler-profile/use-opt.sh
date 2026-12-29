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
[[ $# == 5 && $1 == -passes=* && $2 == --discard-value-names &&
   $3 == *.preopt.bc && $4 == -o && $5 == *.prepartition.bc ]] || die 'unexpected opt invocation'
passes=${1#-passes=}
ABLA_LLVM_TOOLS=$bin "$here/derive.sh" "$3" "$work" "$passes"
# opt can diagnose discarded counts without returning failure.
status=0
"$bin/opt" --disable-vp --fatal-warnings --no-pgo-warn-mismatch=false \
    --no-pgo-warn-mismatch-comdat-weak=false "--pgo-test-profile-file=$work/current.profdata" \
    "-passes=pgo-instr-use,$passes" "${@:2}" 2>"$work/diagnostics" || status=$?
if ((status)) || [[ -s $work/diagnostics ]]; then
    cat "$work/diagnostics" >&2
    die 'profile use failed or emitted diagnostics'
fi
[[ -s $5 ]] || die 'missing optimized bitcode'
mv "$work/digests" "$work/proof"
