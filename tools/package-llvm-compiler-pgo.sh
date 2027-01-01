#!/usr/bin/env bash
# Offline, Linux x86-64 only. See docs/llvm-compiler-pgo.md for the stage order.
set -euo pipefail
export LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=1 GIT_NO_LAZY_FETCH=1
umask 022
root=$(cd "$(dirname "$0")/.." && pwd)
stage=${1:?expected stage}
work=$(realpath -m "${2:?expected work directory}")
llvm=e4da75d481e81131665fbc2c368d3a956bbc4f2b
abla=dc474f39d2a886b4674edb6bb15e9d8beb563030
seed=fd6faa71fadf614c1e1aba01632219e90d672bec3246ca66ed172c7c53f70a42
name="llvm-23.1.3-compiler-pgo-x86_64-linux"
fail() { echo "compiler-pgo: $*" >&2; exit 1; }
[[ $(uname -sm) == 'Linux x86_64' ]] || fail 'requires x86_64 Linux'
mkdir -p "$work"
cd "$work"
check_tools() {
    local tool
    for tool in clang clang++ ld.lld llvm-ar llvm-ranlib llvm-as llvm-profdata; do
        "$tool" --version | grep -E '(^| )23\.1\.3( |$)' >/dev/null || fail "expected $tool 23.1.3"
    done
    [[ $(cmake --version | sed -n 1p) == 'cmake version 4.1.2' ]] || fail 'expected cmake 4.1.2'
    [[ $(ninja --version) == 1.12.1 ]] || fail 'expected ninja 1.12.1'
}
case "$stage" in
prepare)
    check_tools
    repo=$(realpath "${3:?local LLVM Git repository}")
    git -C "$repo" cat-file -e "$llvm^{commit}"
    mkdir src
    git -C "$repo" archive "$llvm" llvm cmake third-party polly libc |
        tar -x -C src --exclude='llvm/test/*' --exclude='libc/test/*'
    (cd "$root/nix" && sha256sum -c - <<'HASHES'
6c5d7db01bf4785d5e84123d3fc416e79567e9f8b36e5e9aa93c5fdd8142b580  llvm-instcombine-fdiv-zero.patch
4fe5b4a9918884ebc5f48faa2a8e882ba2ebcb342d762ba0cc27381a73340a8b  llvm-hoist-spills-order.patch
2061ea915de5f0472d8a039e505b6c51795f1996dfdc38f300940d076401a4b2  llvm-machine-combiner-size.patch
HASHES
    )
    for fix in instcombine-fdiv-zero hoist-spills-order machine-combiner-size; do
        patch -d src/llvm -p1 --fuzz=0 <"$root/nix/llvm-$fix.patch"
    done
    # Only the crash handler needs fortified longjmp. The static runtime lacks
    # glibc file I/O fortify entry points. Keep its header state out of the PCH.
    cat >>src/llvm/lib/Support/CMakeLists.txt <<'CMAKE'

set_source_files_properties(CrashRecoveryContext.cpp PROPERTIES
    SKIP_PRECOMPILE_HEADERS ON COMPILE_OPTIONS "-D_FORTIFY_SOURCE=2")
CMAKE
    printf '%s\n' "$llvm" >source.rev
    ;;
configure)
    check_tools
    [[ $(<source.rev) == "$llvm" ]] || fail 'wrong LLVM source'
    build=${3:?build directory}
    [[ ! -e $build ]] || fail "expected a clean directory for $build"
    case ${4:-} in
        instrument) mode=(-DLLVM_BUILD_INSTRUMENTED=IR) ;;
        use)
            profile=$(realpath "${5:?merged profile}")
            [[ -s $profile ]] || fail 'missing merged profile'
            mode=(-DLLVM_PROFDATA_FILE="$profile")
            ;;
        *) fail 'configure expects instrument or use' ;;
    esac
    flags="-U_FORTIFY_SOURCE -ffile-prefix-map=$work/src=/llvm -ffile-prefix-map=$(realpath -m "$build")=/build"
    cmake -G Ninja -S src/llvm -B "$build" \
        -DCMAKE_C_COMPILER="$(command -v clang)" -DCMAKE_CXX_COMPILER="$(command -v clang++)" \
        -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)" \
        -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" -DCMAKE_BUILD_TYPE=Release \
        -DLLVM_USE_LINKER=lld -DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_ENABLE_RTTI=ON \
        -DLLVM_ENABLE_DUMP=ON -DLLVM_ENABLE_PROJECTS=polly -DLLVM_LINK_LLVM_DYLIB=ON \
        -DLLVM_HOST_TRIPLE=x86_64-unknown-linux-gnu -DLLVM_DEFAULT_TARGET_TRIPLE=x86_64-unknown-linux-gnu \
        -DLLVM_TARGETS_TO_BUILD=all -DLLVM_EXPERIMENTAL_TARGETS_TO_BUILD=Xtensa \
        -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF \
        -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_ZLIB=FORCE_ON -DLLVM_ENABLE_LIBXML2=FORCE_ON \
        -DLLVM_ENABLE_FFI=ON -DLLVM_PARALLEL_LINK_JOBS=1 -DLLVM_ENABLE_LTO=OFF \
        -DLLVM_HAS_LOGF128=OFF -DHAS_LOGF128:BOOL=OFF "${mode[@]}"
    # The Analysis target also probes HAS_LOGF128 independently of LLVM_HAS_LOGF128.
    if grep -Fq -- '-DHAS_LOGF128' "$build/build.ninja"; then fail 'unexpected logf128 folding'; fi
    ;;
build)
    export LLVM_PROFILE_FILE=/dev/null
    exec ninja -C "${3:?build directory}" -j "${4:-8}" opt llc
    ;;
corpus)
    # Use the release payload directly. The installed wrapper replaces ABLA_SYSROOT.
    input=${3:?path to v0.2.105 ablac-dynamic-x86_64-linux}
    mkdir corpus
    git -C "$root" archive "$abla" src stdlib runtime tests/cases/tour | tar -C corpus -x
    cp "$input" corpus/seed
    cd corpus
    echo "$seed  seed" | sha256sum -c -
    chmod +x seed
    ulimit -Ss 131072
    # Absolute module roots would enter the abla.source attributes.
    export ABLA_SYSROOT=. ABLA_STDLIB=stdlib ABLA_DEBUG=0
    mkdir build
    ABLA_COMPILER_BITCODE="$PWD/compiler.bc" ABLA_COMPILER_BITCODE_ONLY=1 \
        ./seed build src/orc_main.ab --offline --no-cache -o build/compiler
    for sample in 04-text 07-collections; do
        ./seed --emit-llvm "tests/cases/tour/$sample.ab" >"$sample.ll"
        llvm-as "$sample.ll" -o "$sample.bc"
    done
    awk -F'"' '/^val BOOTSTRAP_COMPILER_RELEASE_PASSES =$/ { getline; print $2 }' src/toolchain.ab >passes
    [[ -s passes && -s compiler.bc ]] || fail 'incomplete training corpus'
    sha256sum -c "$root/tools/llvm-compiler-pgo-corpus.sha256"
    ;;
train)
    check_tools
    bin=$(realpath "${3:?instrumented build directory}/bin")
    grep -q "^LLVM_BUILD_INSTRUMENTED:STRING=IR$" "$bin/../CMakeCache.txt" || fail "expected an instrumented build"
    (cd corpus && sha256sum -c "$root/tools/llvm-compiler-pgo-corpus.sha256")
    mkdir raw
    export LLVM_PROFILE_FILE="$work/raw/%m.profraw"
    ulimit -Ss 131072
    for sample in 04-text 07-collections compiler; do
        if [[ $sample == compiler ]]; then
            args=("-passes=$(<corpus/passes)" --discard-value-names)
        else
            args=("-internalize-public-api-list=main,abla_start,abla_tls_bytes,abla_tls_init,abla_tls_set"
                -inline-threshold=225 -force-attribute=nounwind '-passes=internalize,default<O2>,globaldce')
        fi
        "$bin/opt" "${args[@]}" "corpus/$sample.bc" -o "$sample.opt.bc"
        "$bin/llc" -filetype=obj -relocation-model=pic -O2 --function-sections --data-sections \
            --align-loops=32 --disable-verify "$sample.opt.bc" -o "$sample.o"
    done
    unset LLVM_PROFILE_FILE
    llvm-profdata merge -j 1 -o compiler.profdata raw/*.profraw
    llvm-profdata show compiler.profdata
    sha256sum compiler.profdata >profile.sha256
    gzip -n -6 -c compiler.profdata >compiler.profdata.gz
    ;;
package)
    check_tools
    build=$(realpath "${3:?profile-use build directory}")
    out=${4:?output directory}
    dest=$out/$name
    profile=$(sed -n 's/^LLVM_PROFDATA_FILE:[^=]*=//p' "$build/CMakeCache.txt")
    [[ -s $profile && -x $build/bin/opt && -x $build/bin/llc ]] || fail 'not a profile-use build'
    sha256sum -c profile.sha256
    cmp compiler.profdata "$profile"
    mkdir -p "$out"
    mkdir "$dest" "$dest/lib"
    # Match bootstrapStaticLlvmOtherTarget. Keep the four compiler targets.
    for archive in "$build"/lib/libLLVM*.a; do
        case ${archive##*/} in
            libLLVMAMDGPU*|libLLVMARC*|libLLVMARM*|libLLVMAVR*|libLLVMBPF*|libLLVMCSKY*|libLLVMDirectX*|libLLVMHexagon*|libLLVMLanai*|libLLVMLoongArch*|libLLVMM68k*|libLLVMMSP430*|libLLVMMips*|libLLVMNVPTX*|libLLVMPowerPC*|libLLVMSPIRV*|libLLVMSparc*|libLLVMSystemZ*|libLLVMVE*|libLLVMXCore*|libLLVMXtensa*) continue ;;
        esac
        install -m644 "$archive" "$dest/lib/"
    done
    for lib in Support Core OptDriver X86CodeGen AArch64CodeGen RISCVCodeGen WebAssemblyCodeGen; do
        [[ -s $dest/lib/libLLVM$lib.a ]] || fail "missing libLLVM$lib.a"
    done
    install -m644 src/llvm/LICENSE.TXT "$dest/"
    printf '%s\n' "$name" >"$dest/lib/abla-compiler-pgo"
    {
        printf 'llvm %s\nabla %s\nseed %s\n' "$llvm" "$abla" "$seed"
        cat profile.sha256 "$root/tools/llvm-compiler-pgo-corpus.sha256"
        (cd "$root" && sha256sum tools/package-llvm-compiler-pgo.sh nix/llvm-{instcombine-fdiv-zero,hoist-spills-order,machine-combiner-size}.patch)
        for tool in clang clang++ ld.lld llvm-ar llvm-ranlib llvm-as llvm-profdata cmake ninja; do
            printf '%s  %s\n' "$(sha256sum <"$(command -v "$tool")" | cut -d' ' -f1)" "$tool"
        done
    } >"$dest/MANIFEST"
    (cd "$dest" && sha256sum MANIFEST LICENSE.TXT lib/abla-compiler-pgo lib/libLLVM*.a >SHA256SUMS)
    (cd "$out" && tar --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner --format=gnu -cf - "$name" |
        xz -T1 -6 >"$name.tar.xz" && sha256sum "$name.tar.xz" >"$name.tar.xz.sha256")
    ;;
*) fail "unknown stage $stage" ;;
esac
