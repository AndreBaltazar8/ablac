#!/usr/bin/env bash
# Called only by the training bootstrap. Redirect the startup assembly call
# after instrumentation so profile_main is outside the measured program.
set -euo pipefail
[[ $1 == -preserve-bc-uselistorder=false && $2 == "-passes=${profile_passes:?}" && ${!#} == *.prepartition.bc ]] ||
    { echo "compiler profile: unexpected opt invocation: $*" >&2; exit 1; }
"${profile_bin:?}/opt" --disable-vp "$1" "-passes=pgo-instr-gen,instrprof,${profile_passes:?}" "${@:3}"
out=${!#}
"${profile_bin:?}/llvm-dis" "$out" -o - |
    awk '/call void asm sideeffect/ { n += gsub(/callq main\\0A/, "callq profile_main\\0A") }
         {print} END {if (n != 1) exit 1}' |
    "${profile_bin:?}/llvm-as" -o "$out.new"
mv "$out.new" "$out"
