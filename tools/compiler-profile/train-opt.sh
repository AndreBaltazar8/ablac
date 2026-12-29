#!/usr/bin/env bash
# Called only by the training bootstrap. Redirect the startup assembly call
# after instrumentation so profile_main is outside the measured program.
set -euo pipefail
[[ $1 == "-passes=${profile_passes:?}" && ${!#} == *.prepartition.bc ]] || exit 1
"${profile_bin:?}/opt" --disable-vp "-passes=pgo-instr-gen,instrprof,${profile_passes:?}" "${@:2}"
out=${!#}
"${profile_bin:?}/llvm-dis" "$out" -o - |
    awk '/call void asm sideeffect/ { n += gsub(/callq main\\0A/, "callq profile_main\\0A") }
         {print} END {if (n != 1) exit 1}' |
    "${profile_bin:?}/llvm-as" -o "$out.new"
mv "$out.new" "$out"
