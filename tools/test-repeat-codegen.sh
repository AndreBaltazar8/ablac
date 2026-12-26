#!/usr/bin/env bash
# Release gate, Linux. Optimize the compiler once, then vary only the address
# layout of fresh code generators (LLVM #249883, spill order in large bodies).
# Usage: tools/test-repeat-codegen.sh build/gate/stage2 build/gate/stage2.bc
set -euo pipefail
export LC_ALL=C
compiler=${1:?expected compiler}
bitcode=${2:?expected compiler bitcode}
root=$(cd "$(dirname "$0")/.." && pwd)
if [[ $(</proc/sys/kernel/randomize_va_space) == 0 ]] || (( (16#$(</proc/self/personality) & 0x40000) != 0 )); then
    echo 'repeat codegen needs address randomization enabled (remove setarch -R)' >&2
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# Match bootstrapPrepareSplitLlvm and bootstrapEmitParallelObject. Get both
# settings from the source rather than keeping a second copy of the pipeline.
source_file=$root/src/toolchain.ab
passes=$(awk -F'"' '/^val BOOTSTRAP_COMPILER_RELEASE_PASSES =$/ { getline; print $2 }' "$source_file")
parts=$(awk '/^val BOOTSTRAP_NATIVE_PARTS = / {print $4}' "$source_file")
[[ -n $passes && $parts =~ ^[1-9][0-9]*$ ]] || { echo 'cannot read compiler release settings' >&2; exit 1; }
input=$work/optimized.bc
opt -passes="$passes" --discard-value-names "$bitcode" -o "$input"
"$compiler" --aot-plan "$input" "$parts"

# Keep each round independent of the object cache, using the same bitcode,
# plan and file names. Compare whole objects, down to relocations and padding.
jobs=$(nproc)
if ((jobs > 8)); then jobs=8; fi
rounds=6
mkdir "$work/first" "$work/current"
for ((round=1; round<=rounds; round++)); do
    seq 0 "$((parts-1))" | xargs -P "$jobs" -I{} "$compiler" --aot-object \
        "$input" "$work/current/{}.o" "$input.plan" '{}'
    changed=()
    for ((part=0; part<parts; part++)); do
        current=$work/current/$part.o
        first=$work/first/$part.o
        [[ -s $current ]] || { echo "missing object for part $part" >&2; exit 1; }
        if ((round == 1)); then
            mv "$current" "$first"
        elif ! cmp -s "$first" "$current"; then
            echo "repeat codegen: part $part differs between runs 1 and $round" >&2
            changed+=("$first" "$current")
        fi
    done
    if ((${#changed[@]})); then
        # The unoptimized module still has the Abla names for the link symbols.
        llvm-dis "$bitcode" -o - | grep -E '^define .*@abla_fn_|^attributes .*"abla[.]source"' > "$work/names"
        for file in "${changed[@]}"; do
            llvm-readelf -SWs "$file" > "$file.symbols"
        done
        node "$root/tools/report-codegen-diff.mjs" "$work/names" "${changed[@]}" >&2
        exit 1
    fi
    rm -f "$work/current/"*.o
done
echo "repeat codegen: $rounds runs of $parts compiler parts agree with address randomization on"
