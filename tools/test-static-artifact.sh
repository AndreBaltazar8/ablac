#!/usr/bin/env bash
# #806 step C, the release side: what a static compiler artifact (build/ablac-static from tools/build-static-compiler.sh) must be before it
# ships next to the dynamic one:
#   1. a static-pie executable with no PT_INTERP and no DT_NEEDED (it needs no loader and no library);
#   2. a smoke compile: it builds and runs a hello-world, and its --version is `ablac <version>` when one is expected;
#   3. the fixpoint: the static compiler builds src/orc_main_static.ab (pass 2), pass 2 builds it again (pass 3), and the two are
#      byte for byte the same. Pass 1, the artifact itself, may differ from pass 2 only when the static table in the generated
#      assembly changed since the compiler that built it (that table comes from the BUILDING compiler's source: two passes before it
#      holds), so pass 1 against pass 2 is reported, and only pass 2 against pass 3 fails the check.
# It needs the static archives again for the self-builds (ABLA_STATIC_LLVM_LIB, ABLA_STATIC_ZLIB; eval "$(tools/static-llvm-env.sh)").
# --empty-path clears PATH for compiler and smoke-program invocations on a native runner.
# Usage: tools/test-static-artifact.sh <static-compiler> [expected-version] [--no-fixpoint] [--empty-path] [--compiler-profile]
set -euo pipefail
export LC_ALL=C
fixpoint=1
compiler_profile=0
runtime_producer=
empty_path=0
args=()
for argument in "$@"; do
    case $argument in
        --no-fixpoint) fixpoint=0 ;;
        --compiler-profile) compiler_profile=1 ;;
        --runtime-producer=*) runtime_producer=${argument#*=} ;;
        --empty-path) empty_path=1 ;;
        *) args+=("$argument") ;;
    esac
done
artifact=${args[0]:?usage: tools/test-static-artifact.sh <static-compiler> [expected-version] [--no-fixpoint]}
expected_version=${args[1]:-}
[[ $artifact == /* ]] || artifact="$PWD/$artifact"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
source "$root/tools/aarch64-test-runner.sh"
[[ $(uname -s) == Linux ]] || { echo 'static artifact: Linux only'; exit 0; }
[[ -x $artifact ]] || { echo "static artifact: $artifact is not an executable" >&2; exit 1; }
# An AArch64 artifact runs natively on an AArch64 host and under qemu-aarch64 on an x86-64 one (the build it makes is for the machine it runs on); the
# fixpoint of an AArch64 artifact is not run under emulation unless STATIC_ARTIFACT_FIXPOINT_AARCH64=1 (it is two builds of the compiler, an hour of qemu).
runner=()
program_runner=()
machine=$(readelf -hW "$artifact" | awk -F: '/Machine:/ { gsub(/^ +| +$/, "", $2); print $2 }')
case $machine in
    *AArch64*)
        if [[ $(uname -m) != aarch64 ]]; then
            command -v qemu-aarch64 > /dev/null || { echo "static artifact: $artifact is an AArch64 file and this host has no qemu-aarch64" >&2; exit 1; }
            runner=(qemu-aarch64)
            program_runner=(aarch64_run --)
        fi
        if ((fixpoint)) && [[ ${STATIC_ARTIFACT_FIXPOINT_AARCH64:-0} != 1 ]]; then
            fixpoint=0
            echo "static artifact: no fixpoint for an AArch64 file (STATIC_ARTIFACT_FIXPOINT_AARCH64=1 asks for it)"
        fi ;;
    *X86-64*|*x86-64*) ;;
    *) echo "static artifact: unexpected machine [$machine]" >&2; exit 1 ;;
esac
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-8192}   # the self-builds of the fixpoint need more than the launcher's 2048 MB default
out=${STATIC_ARTIFACT_OUTPUT:-build/static-artifact}
rm -rf "$out"
mkdir -p "$out"
fail() { echo "static artifact: $*" >&2; exit 1; }
if ((empty_path)); then
    ((${#runner[@]} == 0)) || fail "--empty-path requires a native runner"
    runner=(env PATH=)
    program_runner=("${runner[@]}")
fi

# 1. no interpreter, no needed library
segments=$(readelf -lW "$artifact")
if [[ $segments == *INTERP* ]]; then fail "$artifact has a PT_INTERP (it needs a loader)"; fi
needed=$(readelf -dW "$artifact" | grep -c '(NEEDED)' || true)
[[ $needed == 0 ]] || fail "$artifact has $needed DT_NEEDED entries: $(readelf -dW "$artifact" | grep '(NEEDED)' | tr -s ' ' | tr '\n' ' ')"
header=$(readelf -hW "$artifact")
[[ $header == *'Type:'*DYN* ]] || fail "$artifact is not a position-independent executable (static-pie)"
echo "static artifact: no PT_INTERP, no DT_NEEDED"

# 2. smoke compile
if [[ -n $expected_version ]]; then
    version=$("${program_runner[@]}" "$artifact" --version)
    [[ $version == "ablac $expected_version" ]] || fail "--version is '$version', expected 'ablac $expected_version'"
fi
printf 'import "abla/io"\nfun main: int {\n    println("static hello")\n    0\n}\n' > "$out/hello.ab"
"${runner[@]}" "$artifact" build "$out/hello.ab" -o "$out/hello" --no-cache > "$out/hello.build.log" 2>&1 || { tail -5 "$out/hello.build.log" >&2; fail "the smoke compile failed"; }
[[ $("${program_runner[@]}" "$out/hello") == "static hello" ]] || fail "the smoke program printed the wrong text"
echo "static artifact: smoke compile ran"

# The bundled opt must plan after the last transformation. A dead definition
# disappears, declarations don't get units, and ties go to the first minimum.
if [[ $(uname -m) == x86_64 && $machine == *X86-64* ]]; then
    cat > "$out/plan.ll" <<'IR'
define internal void @dead() { ret void }
define i32 @a() { ret i32 1 }
declare i32 @external()
define i32 @b() { ret i32 2 }
define i32 @c() {
  %n = call i32 @external()
  %r = add i32 %n, 1
  ret i32 %r
}
define i32 @d() { ret i32 4 }
IR
    "${runner[@]}" "$artifact" --llvm-tool opt -passes=globaldce "$out/plan.ll" -o "$out/eager.bc"
    "${runner[@]}" "$artifact" --aot-plan "$out/eager.bc" 2 --sizes > "$out/eager.sizes"
    "${runner[@]}" "$artifact" --llvm-tool opt-plan "$out/live.plan" 2 "$out/plan.ll" 1 \
        -passes=globaldce,abla-release-plan "$out/plan.ll" -o "$out/live.bc" > "$out/live.sizes"
    cmp "$out/eager.bc" "$out/live.bc"
    cmp "$out/eager.bc.plan" "$out/live.plan"
    cmp "$out/eager.sizes" "$out/live.sizes"
    # No success signal for a failed write, even if opening the file worked.
    "${runner[@]}" "$artifact" --llvm-tool opt-plan /dev/full 2 "$out/plan.ll" 1 \
        -passes=globaldce,abla-release-plan "$out/plan.ll" -o "$out/retry.bc" > "$out/retry.sizes"
    [[ ! -s "$out/retry.sizes" ]] || fail "published hints after a failed plan write"
    cmp "$out/eager.bc" "$out/retry.bc"
    # opt ends as soon as its output is complete, which then replaces the file opt opened when it started.
    # With a pass after the plan, or a device as the output, opt writes it itself.
    printf old > "$out/whole.bc"
    ln "$out/whole.bc" "$out/whole.old"
    "${runner[@]}" "$artifact" --llvm-tool opt-plan "$out/whole.plan" 2 "$out/plan.ll" 1 -preserve-bc-uselistorder=false \
        -passes=globaldce,abla-release-plan "$out/plan.ll" -o "$out/whole.bc" > "$out/whole.sizes"
    cmp "$out/eager.bc" "$out/whole.bc"
    cmp "$out/eager.bc.plan" "$out/whole.plan"
    cmp "$out/eager.sizes" "$out/whole.sizes"
    [[ ! $out/whole.bc -ef $out/whole.old ]] || fail "opt went on after its output was complete"
    [[ ! -e $out/whole.bc.new ]] || fail "opt left its temporary output"
    "${runner[@]}" "$artifact" --llvm-tool opt-plan "$out/after.plan" 2 "$out/plan.ll" 1 -preserve-bc-uselistorder=false \
        -passes=abla-release-plan,globaldce "$out/plan.ll" -o "$out/after.bc" > /dev/null
    cmp "$out/eager.bc" "$out/after.bc"
    for target in /dev/full "$out/missing/whole.bc"; do
        if "${runner[@]}" "$artifact" --llvm-tool opt-plan "$out/full.plan" 2 "$out/plan.ll" 1 -preserve-bc-uselistorder=false \
            -passes=globaldce,abla-release-plan "$out/plan.ll" -o "$target" > /dev/null 2> "$out/full.err"; then
            fail "opt reported success for the output $target"
        fi
        [[ -s $out/full.err ]] || fail "opt gave no reason for the output $target"
    done
    # The parallel cleanup in the static compiler's opt: processes of its own C library, and the same bitcode from any number of them.
    "${runner[@]}" "$artifact" --llvm-tool opt -passes=verify "$out/plan.ll" -o "$out/parts.bc"
    for jobs in 1 8; do
        "${runner[@]}" "$artifact" --llvm-tool opt-plan "$out/parts.$jobs.plan" 2 "$out/parts.bc" "$jobs" \
            -passes=abla-parallel-prepare,abla-release-plan "$out/parts.bc" -o "$out/parts.$jobs.bc" > /dev/null
    done
    cmp "$out/parts.1.bc" "$out/parts.8.bc"
    [[ -s $out/parts.8.plan ]] || fail "no plan after the parallel cleanup"
    echo "static artifact: release plan, launch hints and bitcode match"
    "$root/tools/test-optimized-emission.sh" "$artifact" static
fi

# 2b. compile-time code that builds LLVM IR (the compiler's own backend, as tests/cases/modules/lowered-ir-cache's `#` side does) runs
# natively in the JIT tier: its slice calls LLVM's C API, which the static compiler answers from its own table
# (src/static_llvm_symbols.ab). Without them ORC cannot resolve LLVMContextCreate and the slice is interpreted instead. An object
# only: linking a program that uses LLVM with the static compiler is its own matter (with ABLA_STATIC_LLVM_LIB set the
# link takes the static C library's aliases, which such a program does not carry). Native only
# (under qemu the compile-time JIT builds are an hour).
if ((${#runner[@]} == 0)) || ((empty_path)); then
    mkdir -p "$out/ct-jit"
    sed -E -e "s#\"\\.\\./\\.\\./\\.\\./src/#\"$root/src/#" -e 's/^fun main: int/fun parityMainBody(): int/' \
        tests/cases/modules/lowered-ir-cache.ab > "$out/ct-jit/main.ab"
    printf '\nfun main: int = #parityMainBody()\n' >> "$out/ct-jit/main.ab"
    cp "$out/ct-jit/main.ab" "$out/ct-jit/ungranted.ab"
    # The compile capabilities it needs (what tools/test-compile-time-parity.sh ends up granting it), and any a later build is denied.
    capabilities=(filesystem.read filesystem.write environment process.io network clock random trusted.native)
    for round in 1 2 3 4; do
        list="" grants=""
        for capability in "${capabilities[@]}"; do list="${list:+$list, }\"$capability\""; grants="$grants#compilerGrant(\"$capability\")\n"; done
        printf 'compileCapabilities = [%s]\n' "$list" > "$out/ct-jit/abla.toml"
        { printf 'import "abla/compiler"\n%b' "$grants"; cat "$out/ct-jit/ungranted.ab"; } > "$out/ct-jit/main.ab"
        status=0
        ABLA_COMPILE_EVAL=jit ABLA_COMPILE_EVAL_TRACE=1 "${runner[@]}" "$artifact" --diagnostic-format=legacy build "$out/ct-jit/main.ab" -o "$out/ct-jit/main.o" \
            --emit object --no-cache > "$out/ct-jit/build.log" 2>&1 || status=$?
        ((status != 0)) || break
        denied=$(sed -n 's/^error\[E_SEMANTIC\]: compile.effect-denied:\([a-z.]*\).*/\1/p' "$out/ct-jit/build.log" | sort -u)
        added=0
        for capability in $denied; do
            [[ " ${capabilities[*]} " == *" $capability "* ]] || { capabilities+=("$capability"); added=1; }
        done
        ((added)) || { { grep -E "^error|^panic|interpreted at" "$out/ct-jit/build.log" | head -10; tail -5 "$out/ct-jit/build.log"; } >&2; fail "the compile-time JIT case did not build"; }
    done
    ((status == 0)) || fail "the compile-time JIT case did not build after granting ${capabilities[*]}"
    ! grep 'note\[ct-jit\]: interpreted at' "$out/ct-jit/build.log" > /dev/null ||
        fail "lowered-ir-cache's # side was interpreted, not native: $(grep -m2 'interpreted at' "$out/ct-jit/build.log")"
    grep 'note\[ct-jit\]: native at' "$out/ct-jit/build.log" > /dev/null || fail "lowered-ir-cache's # side did not run in the JIT"
    echo "static artifact: compile-time JIT of LLVM C API code is native"
    # 2c. The same program, linked and run, with ABLA_STATIC_LLVM_LIB set (the static compiler's own archives): a program that
    # uses LLVM but not Abla's C library links libLLVM, not LLVM's archives with the C library's aliases it does not carry
    # (#1325: ld.lld "symbol not found: abla_libc_signal").
    if [[ -n ${ABLA_STATIC_LLVM_LIB:-} ]]; then
        "${runner[@]}" "$artifact" build "$out/ct-jit/main.ab" -o "$out/ct-jit/main" --no-cache > "$out/ct-jit/link.log" 2>&1 ||
            { tail -5 "$out/ct-jit/link.log" >&2; fail "a program that uses LLVM did not link with ABLA_STATIC_LLVM_LIB set"; }
        status=0
        "${program_runner[@]}" "$out/ct-jit/main" > /dev/null 2>&1 || status=$?
        [[ $status == 42 ]] || fail "the program that uses LLVM gave $status, not 42"
        echo "static artifact: a program that uses LLVM links and runs with ABLA_STATIC_LLVM_LIB set"
    fi
fi

# Check live body printing with the pinned LLVM used by the static compiler.
if [[ -n ${ABLA_STATIC_LLVM_INCLUDE:-} && -n ${ABLA_STATIC_LLVM_LIB:-} && -n ${ABLA_STATIC_ZLIB:-} && $(uname -m) == x86_64 && $machine == *X86-64* ]]; then
    c++ -std=c++17 -fno-exceptions -fno-rtti -I"$ABLA_STATIC_LLVM_INCLUDE" tools/test-live-printer.cpp \
        -Wl,--start-group "$ABLA_STATIC_LLVM_LIB"/libLLVM*.a -Wl,--end-group "$ABLA_STATIC_ZLIB/libz.a" \
        -lm -ldl -lpthread -o "$out/test-live-printer"
    "$out/test-live-printer" || fail "live function printer differs from LLVM"
fi

# The release compiler carries the LLJIT TLS shim and relocatable linker.
if ((compiler_profile)) && [[ $(uname -m) == x86_64 && $machine == *X86-64* ]]; then
    tools/test-live-runtime.sh "$artifact" --balanced
fi

# 3. the fixpoint
if ((fixpoint)); then
    [[ -n ${ABLA_STATIC_LLVM_LIB:-} && -f ${ABLA_STATIC_LLVM_LIB}/libLLVMSupport.a ]] ||
        fail 'the fixpoint needs ABLA_STATIC_LLVM_LIB (eval "$(tools/static-llvm-env.sh)"), or pass --no-fixpoint'
    if ((compiler_profile)) && [[ -n $runtime_producer ]]; then
        tools/compiler-profile/runtime.sh "$runtime_producer" build/orc-profile
    fi
    if ((compiler_profile)); then
        tools/test-live-runtime.sh "$artifact" build/orc-profile/host.ab
    fi
    rebuild() {
        if ((compiler_profile)); then
            tools/compiler-profile/build.sh "$1" "$2"
        else
            "${runner[@]}" "$1" build src/orc_main_static.ab -o "$2" --no-cache
        fi
    }
    rebuild "$artifact" "$out/pass2" > "$out/pass2.log" 2>&1 || { tail -8 "$out/pass2.log" >&2; fail "the static compiler cannot build itself (pass 2)"; }
    rebuild "$out/pass2" "$out/pass3" > "$out/pass3.log" 2>&1 || { tail -8 "$out/pass3.log" >&2; fail "pass 2 cannot build the compiler (pass 3)"; }
    if ((compiler_profile)); then
        grep -h "^PGO " "$out/pass2.log" "$out/pass3.log"
        cmp "$artifact" "$out/pass2" || fail "profiled compiler differs from pass 2"
    fi
    cmp -s "$out/pass2" "$out/pass3" || fail "no fixpoint: pass 2 and pass 3 differ ($(sha256sum < "$out/pass2" | cut -c1-12) vs $(sha256sum < "$out/pass3" | cut -c1-12))"
    if cmp -s "$artifact" "$out/pass2"; then echo "static artifact: fixpoint (the artifact, pass 2 and pass 3 are the same $(wc -c < "$out/pass2") bytes)"
    else echo "static artifact: fixpoint (pass 2 == pass 3, $(wc -c < "$out/pass2") bytes; the artifact differs from them: its builder's static table was older)"; fi
fi
if [[ $machine == *X86-64* || $machine == *x86-64* ]]; then
    if [[ -n ${ABLA_STATIC_LLVM_LIB:-} && -f $ABLA_STATIC_LLVM_LIB/abla-compiler-pgo ]]; then
        tools/test-llvm-compiler-pgo.sh "$artifact" "${ABLA_LLVM_TOOLS:?compiler PGO check needs reference LLVM tools}"
    else
        echo "static artifact: skipping compiler PGO check (no local compiler PGO package selected)"
    fi
fi
echo "static artifact: ok"
