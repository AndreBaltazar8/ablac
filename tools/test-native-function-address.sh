#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
program=$("$project_root/tools/compiler-api-test-program.sh" "$compiler")

set +e
ABLA_COMPILER_API_CASE=native-address "$program"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    exit 1
fi

echo 'Native function address lowering passed'

# Keep both the broad compatibility import and the narrow runtime import
# usable under strict visibility through the compatibility re-export.
imports_directory="$project_root/build/native-function-address-imports"
mkdir -p "$imports_directory"
cat > "$imports_directory/facade.ab" <<'ABLA'
export import "abla/unsafe/native"
fun exportedProbe(): i32 = i32(42)
ABLA
cat > "$imports_directory/ordinary.ab" <<'ABLA'
// This is an ordinary function, despite sharing an intrinsic's source name.
fun nativeFunctionAddress(function: any): int = 42
ABLA
for form in old narrow old-alias narrow-alias re-export re-export-alias ordinary-alias; do
    source_file="$imports_directory/$form.ab"
    case $form in
        old)
            imported='import "abla/unsafe/native"'
            address='nativeFunctionAddress(probe)'
            result='callNativeI32Zero(address) == 42'
            ;;
        narrow)
            imported='import "abla/unsafe/native/function-address"'
            address='nativeFunctionAddress(probe)'
            result='address != 0'
            ;;
        old-alias)
            imported='import "abla/unsafe/native" as native'
            address='native.nativeFunctionAddress(probe)'
            result='native.callNativeI32Zero(address) == 42'
            ;;
        narrow-alias)
            imported='import "abla/unsafe/native/function-address" as addressApi
import "abla/unsafe/native"'
            address='addressApi.nativeFunctionAddress(probe)'
            result='callNativeI32Zero(address) == 42'
            ;;
        re-export)
            imported='import "facade.ab"'
            address='nativeFunctionAddress(exportedProbe)'
            result='callNativeI32Zero(address) == 42'
            ;;
        re-export-alias)
            imported='import "facade.ab" as facade'
            address='facade.nativeFunctionAddress(facade.exportedProbe)'
            result='facade.callNativeI32Zero(address) == 42'
            ;;
        ordinary-alias)
            imported='import "ordinary.ab" as ordinary'
            address='ordinary.nativeFunctionAddress(probe)'
            result='address == 42'
            ;;
    esac
    cat > "$source_file" <<EOF
$imported
fun probe(): i32 = i32(42)
trusted fun main: int {
    val address = $address
    if ($result) 42 else 1
}
EOF
    "$compiler" build "$source_file" -o "$imports_directory/program" \
        --fast --strict-imports --no-cache
    status=0
    "$imports_directory/program" || status=$?
    [[ $status == 42 ]] || { echo "native function address imports: $form exited $status" >&2; exit 1; }
done
# Qualification must preserve the intrinsic's checked operand contract too.
for invalid in managed local-alias; do
    if [[ $invalid == managed ]]; then
        target='fun probe(value: string): int = value.size'
        argument=probe
        setup=''
    else
        target='fun probe(): i32 = i32(42)'
        argument=alias
        setup='val alias = probe'
    fi
    cat > "$imports_directory/invalid-$invalid.ab" <<EOF
import "abla/unsafe/native/function-address" as addressApi
$target
trusted fun main: int {
    $setup
    addressApi.nativeFunctionAddress($argument)
}
EOF
    if "$compiler" --emit-llvm "$imports_directory/invalid-$invalid.ab" \
        > "$imports_directory/invalid-$invalid.ll" \
        2> "$imports_directory/invalid-$invalid.log"; then
        echo "native function address imports: accepted invalid $invalid operand" >&2
        exit 1
    fi
    log=$imports_directory/invalid-$invalid.log
    grep -F 'error[E_SEMANTIC]: `nativeFunctionAddress` needs a named top-level function' "$log" >/dev/null
    grep -F 'i32, u32, int (i64), u64, f32 or f64' "$log" >/dev/null
    grep -F "invalid-$invalid.ab:5:" "$log" >/dev/null
    if grep -F 'error[E_IR_' "$log"; then exit 1; fi
done

# Catch invalid callback types in analysis too, before any backend runs.
cat > "$imports_directory/pointer.ab" <<'ABLA'
import "abla/unsafe/native/function-address"
fun compare(left: i64*, right: i64*): i32 = i32(0)
trusted fun main: int = nativeFunctionAddress(compare)
ABLA
for mode in check fast release; do
    case $mode in
        check) args=(check) ;;
        fast) args=(build --fast) ;;
        release) args=(build) ;;
    esac
    log=$imports_directory/pointer-$mode.log
    if "$compiler" "${args[@]}" "$imports_directory/pointer.ab" >"$log" 2>&1; then
        echo "native function address: accepted pointer parameters in $mode" >&2
        exit 1
    fi
    grep -F 'error[E_SEMANTIC]: `nativeFunctionAddress` needs a named top-level function' "$log" >/dev/null
    grep -F 'pointer.ab:3:25' "$log" >/dev/null
    [[ $(grep -c '^error\[' "$log") == 1 ]] || { cat "$log" >&2; exit 1; }
done
# A naked function's address is its own first instruction, with no adapter that calls it: a signal return or an
# interrupt entry finds the stack as the processor left it. (0xc3 is `ret` on x86-64; the bytes are never run.)
cat > "$imports_directory/naked.ab" <<'ABLA'
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"
import "abla/unsafe/native/function-address"
trusted noescape extern:"inline-assembly" fun assembly(template: string, constraints: string): void
@naked
trusted fun entry(): void = assembly(".byte 0xc3, 0x5a, 0xa5, 0x3c", "")
trusted fun main: int {
    val at = nativePointerFromAddress(nativeFunctionAddress(entry))
    val marks = [195, 90, 165, 60]
    for (i in 0 until 4) if (ablaUnsafeLoadU8(ablaUnsafePointerOffset(at, i)) != marks[i]) return 1
    42
}
ABLA
for mode in --fast --release; do
    options=(); [[ $mode == --fast ]] && options=(--fast)
    "$compiler" build "$imports_directory/naked.ab" -o "$imports_directory/naked" ${options[@]+"${options[@]}"} --no-cache
    status=0; "$imports_directory/naked" || status=$?
    [[ $status == 42 ]] || { echo "native function address: a naked function's address is not its body ($mode)" >&2; exit 1; }
done
cat > "$imports_directory/missing.ab" <<'ABLA'
fun probe(): i32 = i32(42)
fun main: int = if (nativeFunctionAddress(probe) != 0) 42 else 1
ABLA
if "$compiler" build "$imports_directory/missing.ab" -o "$imports_directory/missing" \
    --fast --strict-imports --visibility-report "$imports_directory/missing.tsv" \
    --no-cache > "$imports_directory/missing.log" 2>&1; then
    echo 'native function address imports: strict code without the import was accepted' >&2
    exit 1
fi
grep -qF 'error[E_NAME_NOT_IMPORTED]' "$imports_directory/missing.log"
grep -qF 'nativeFunctionAddress' "$imports_directory/missing.log"
grep -qF 'abla/unsafe/native/function-address' "$imports_directory/missing.log"
grep -qF 'nativeFunctionAddress' "$imports_directory/missing.tsv"
grep -qF 'abla/unsafe/native/function-address' "$imports_directory/missing.tsv"
echo 'native function address imports: old/narrow paths, aliases, re-exports and strict visibility diagnostics'
