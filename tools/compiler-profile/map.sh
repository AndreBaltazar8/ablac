#!/usr/bin/env bash
# The LLVM pass supplies both the actual profile name (including the module
# prefix for locals) and its control-flow hash. Preserve all 64 bits as text.
set -euo pipefail
export LC_ALL=C
"${ABLA_LLVM_TOOLS:?}/opt" --disable-vp -passes=pgo-instr-gen -S "$1" -o - |
awk '
/^@__profn_/ {
    split($0, part, /"/)
    if (part[2] !~ /^[A-Za-z0-9_.;]+$/ || $1 in name) exit 1
    name[$1] = part[2]
}
/call void @llvm.instrprof.increment\(ptr @__profn_/ && /i32 0\)/ {
    sub(/,$/, "", $4)
    sub(/,$/, "", $6)
    sub(/,$/, "", $8)
    if (!($4 in name) || ++seen[$4] != 1) exit 1
    printf "%s\t%s\t%s\n", name[$4], $6, $8
    ++records
}
END {if (!records || records != length(name)) exit 1}
' | sort
