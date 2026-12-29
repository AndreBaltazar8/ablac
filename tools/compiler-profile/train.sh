#!/usr/bin/env bash
# Full refresh from local source checkouts and a fixed dynamic compiler.
# Usage: tools/compiler-profile/train.sh COMPILER PROJECTS-DIR NEW-OUTPUT-DIR
set -euo pipefail
export LC_ALL=C GIT_NO_LAZY_FETCH=1
compiler=$(realpath "${1:?dynamic compiler}")
projects=$(realpath "${2:?local projects directory}")
out=$(realpath -m "${3:?new output directory}")
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."
[[ $(uname -sm) == 'Linux x86_64' && -z ${ABLA_STATIC_TARGET:-} && ! -e $out ]]
git diff --quiet HEAD -- src stdlib runtime || { echo "dirty compiler inputs" >&2; exit 1; }
qr=d89ef2b72b0a98964155d26f5abe7acf1fac6a3a
pdf=5752727eb63cf746ce8f4d4a084229e99d88543d
profile_work=$(mktemp -d)
trap 'rm -rf "$profile_work"' EXIT
export profile_work ABLA_SYSROOT=$PWD ABLA_STDLIB=$PWD/stdlib ABLA_DEBUG=0
profile_bin=${ABLA_LLVM_TOOLS:?use the development shell}
profile_clang=$(command -v clang)
profile_runtime=$(clang -print-file-name=libclang_rt.profile-x86_64.a)
profile_passes=$(awk -F'"' '/^val BOOTSTRAP_COMPILER_RELEASE_PASSES =$/ {getline; print $2}' src/toolchain.ab)
export profile_bin profile_clang profile_runtime profile_passes
[[ -s $profile_runtime && -n $profile_passes ]]
"$profile_bin/opt" --version | grep -F 'LLVM version 23.1.3' >/dev/null
mkdir "$profile_work"/{bin,raw,qr,pdf}
git -C "$projects/abla-qr" archive "$qr" src tools abla.toml | tar -C "$profile_work/qr" -xf -
git -C "$projects/abla-pdf" archive "$pdf" src examples abla.toml | tar -C "$profile_work/pdf" -xf -
clang -O2 -ffreestanding -fPIC -fno-stack-protector -DRAW="\"$profile_work/raw\"" \
    -c "$here/write.c" -o "$profile_work/write.o"
ln -s "$here/train-opt.sh" "$profile_work/bin/opt"
ln -s "$here/train-clang.sh" "$profile_work/bin/clang"
ln -s "$profile_bin/llc" "$profile_work/bin/llc"
(
    vars=$(tools/static-llvm-env.sh)
    eval "$vars"
    export ABLA_COMPILER_BITCODE="$profile_work/input.bc" ABLA_LLVM_TOOLS="$profile_work/bin"
    export PATH="$profile_work/bin:$PATH" ABLA_LINK_DIRECT=0 ABLA_RELEASE_PLAN_PLUGIN=
    tools/build-static-compiler.sh "$compiler" "$profile_work/instrumented"
)
unset ABLA_STATIC_LLD_LIB ABLA_STATIC_LLVM_LIB ABLA_STATIC_ZLIB
for input in tests/cases/tour/01-hello.ab "$profile_work/qr/tools/qrtool.ab" \
             "$profile_work/pdf/examples/invoice.ab" src/orc_main.ab; do
    "$profile_work/instrumented" build "$input" --offline --no-cache -o "$profile_work/program" &
    pid=$!
    wait "$pid"
    printf -v raw '%s/raw/%010d.profraw' "$profile_work" "$pid"
    [[ -s $raw ]] || { echo "missing profile for $input" >&2; exit 1; }
done
mkdir "$out"
"$here/map.sh" "$profile_work/input.bc" >"$out/training.tsv"
"$profile_bin/llvm-profdata" merge --text -j 1 -o "$out/compiler.proftext" "$profile_work"/raw/*.profraw
{
    echo "llvm 23.1.3"
    echo "source $(git rev-parse HEAD)"
    echo "qr $qr"
    echo "pdf $pdf"
    echo "input $(sha256sum <"$profile_work/input.bc" | cut -d' ' -f1)"
    echo "pipeline $(printf '%s' "$profile_passes" | sha256sum | cut -d' ' -f1)"
    for file in training.tsv compiler.proftext; do
        echo "$file $(sha256sum <"$out/$file" | cut -d' ' -f1)"
    done
} >"$out/manifest"
cat "$out/manifest"
