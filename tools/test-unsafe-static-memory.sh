#!/usr/bin/env bash
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
output_directory=$project_root/build/tests/unsafe-static-memory
source_file=$project_root/tests/cases/modules/unsafe-static-memory.ab
bytes_source=$project_root/tests/cases/modules/native-static-bytes.ab
linked_source=$project_root/tests/cases/native/internal-linked-static.ab
section_tls_source=$project_root/tests/cases/native/section-linked-thread-local.ab
linker_symbol_source=$project_root/tests/cases/native/linker-symbol-module-value.ab
u32s_source=$project_root/tests/cases/native/static-u32s-module-value.ab
mkdir -p "$output_directory"

"$compiler" --emit-llvm "$source_file" > "$output_directory/program.ll"
grep -Eq '@abla_static_.* = internal global \[32 x i8\] zeroinitializer' \
    "$output_directory/program.ll"
if grep -Fq '@__ablaRuntimeAllocateLayout' "$output_directory/program.ll"; then
    echo 'static storage unexpectedly calls the runtime allocator' >&2
    exit 1
fi

"$compiler" --emit-llvm "$linked_source" \
    > "$output_directory/internal-linked.ll"
grep -Eq \
    '^@abla_test_internal_storage = internal global \[8 x i8\] zeroinitializer' \
    "$output_directory/internal-linked.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @abla_test_internal_storage to i64\), align 8$' \
    "$output_directory/internal-linked.ll"
grep -Eq \
    '^@llvm\.used = .*@abla_test_internal_storage' \
    "$output_directory/internal-linked.ll"

"$compiler" --emit-llvm "$section_tls_source" \
    > "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^@abla_test_internal_section_bytes = internal constant \[4 x i8\] c"ABCD", section "\.rodata\.abla_test", align 4$' \
    "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^@abla_test_internal_section_words = internal constant \[2 x i32\] \[i32 ptrtoint \(ptr @.*_direct to i32\), i32 65538\], section "\.abla_registry\.123", align 4$' \
    "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^define internal i64 @.*_direct\(i64 .+\).*section "\.text\.abla_test_callback" \{$' \
    "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @abla_test_internal_section_bytes to i64\), align 8$' \
    "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^@abla_test_section_tls = thread_local global \[4 x i8\] zeroinitializer, section "\.tdata\.abla_test", align 4$' \
    "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^@abla_test_internal_section_tls = internal thread_local global \[4 x i8\] zeroinitializer, section "\.tbss\.abla_test", align 4$' \
    "$output_directory/section-linked-thread-local.ll"
grep -Eq \
    '^@llvm\.used = .*@abla_test_internal_section_bytes.*@abla_test_internal_section_words.*@abla_test_internal_section_tls' \
    "$output_directory/section-linked-thread-local.ll"

# Section names and flags are ELF semantics (a Mach-O section specifier is
# "segment,section"), so the object is emitted for the ELF target on any host.
"$compiler" build "$section_tls_source" --target x86_64-linux --emit object \
    -o "$output_directory/section-linked-thread-local.o"
llvm-readelf -SW "$output_directory/section-linked-thread-local.o" \
    > "$output_directory/section-linked-thread-local.sections"
grep -Eq \
    '\.rodata\.abla_test[[:space:]]+PROGBITS.*[[:space:]]AR[[:space:]]' \
    "$output_directory/section-linked-thread-local.sections"
grep -Eq \
    '\.abla_registry\.123[[:space:]]+PROGBITS.*[[:space:]]W?AR[[:space:]]' \
    "$output_directory/section-linked-thread-local.sections"
grep -Eq \
    '\.tbss\.abla_test[[:space:]]+NOBITS.*[[:space:]]WATR[[:space:]]' \
    "$output_directory/section-linked-thread-local.sections"

"$compiler" --emit-llvm "$bytes_source" \
    > "$output_directory/native-static-bytes.ll"
grep -Eq \
    '^@.*\.native\.bytes = private unnamed_addr constant .* align 8$' \
    "$output_directory/native-static-bytes.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @.*\.native\.bytes to i64\), align 8$' \
    "$output_directory/native-static-bytes.ll"

"$compiler" --emit-llvm "$source_file" \
    > "$output_directory/unsafe-static-memory.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @abla_static_.* to i64\), align 8$' \
    "$output_directory/unsafe-static-memory.ll"

"$compiler" --emit-llvm "$linker_symbol_source" \
    > "$output_directory/linker-symbol-module-value.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @abla_test_linker_boundary to i64\), align 8$' \
    "$output_directory/linker-symbol-module-value.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i32 ptrtoint \(ptr @abla_test_linker_boundary_32 to i32\), align 4$' \
    "$output_directory/linker-symbol-module-value.ll"

"$compiler" --emit-llvm "$u32s_source" \
    > "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    '^@.*\.native\.u32s = private unnamed_addr constant \[5 x i32\] \[' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    'i32 ptrtoint \(ptr @.*\.native\.bytes to i32\)' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    'i32 ptrtoint \(ptr @.*_native_adapter to i32\)' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @.*\.native\.u32s to i64\), align 8$' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    '^@.*\.native\.mutable\.u32s = private global \[4 x i32\] \[' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @.*\.native\.mutable\.u32s to i64\), align 8$' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    '^@.*\.native\.mutable\.bytes = private global \[4 x i8\] c"wxyz", align 8$' \
    "$output_directory/static-u32s-module-value.ll"
grep -Eq \
    '^@abla_global_.* = internal constant i64 ptrtoint \(ptr @.*\.native\.mutable\.bytes to i64\), align 8$' \
    "$output_directory/static-u32s-module-value.ll"

"$compiler" build "$source_file" -o "$output_directory/program"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/program"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    printf 'static memory fixture returned %d, expected 42\n' "$status" >&2
    exit 1
fi

# A word table written inside a function holds its own words in both kinds of build.
for mode in optimized fast; do
    options=(); [[ $mode == fast ]] && options=(--fast)
    "$compiler" build "$project_root/tests/cases/native/static-u32s-in-function.ab" \
        -o "$output_directory/in-function" ${options[@]+"${options[@]}"}
    words=$("$output_directory/in-function")
    [[ $words == $'5 6 4294967295\n7 8 4294967295\n3333 4444' ]] ||
        { printf 'static memory: a word table in a function holds other words (%s):\n%s\n' "$mode" "$words" >&2; exit 1; }
done

echo 'unsafe static memory BSS lowering passed'

# A definition is identified by its source site, not by how often it is
# reached. Different sites cannot specify the same object name, even
# across sections or across kinds of static storage.
storage="$output_directory/storage"
mkdir -p "$storage"
cat > "$storage/first.ab" <<'ABLA'
import "abla/unsafe/memory/raw"
val first = nativeInternalSectionBytes("A", "sharedCell", ".a", 1)
ABLA
for second in 'nativeInternalSectionBytes("B", "sharedCell", ".b", 1)' \
    'nativeInternalSectionU32s([5], "shared" + "Cell", ".b")' \
    'nativeInternalLinkedStaticAllocate(8, "sharedCell")' \
    'nativeLinkedStaticAllocate(8, "sharedCell")' \
    'nativeLinkedThreadLocalAllocate(8, "sharedCell")' \
    'nativeSectionLinkedThreadLocalAllocate(8, "sharedCell", ".tdata", 8)' \
    'nativeInternalSectionThreadLocalAllocate(8, "sharedCell", ".tbss", 8)'; do
    cat > "$storage/second.ab" <<ABLA
import "./first.ab"
import "abla/unsafe/memory/raw"
val other = $second
fun main: int = if (first == other) 1 else 0
ABLA
    for mode in check 'build --fast' build; do
        if "$compiler" $mode "$storage/second.ab" >"$storage/log" 2>&1; then
            echo "duplicate storage accepted: $mode $second" >&2
            exit 1
        fi
        grep -Fq 'This link name already defines storage' "$storage/log" &&
            grep -Eq '^  --> .*second.ab:3:' "$storage/log" &&
            grep -Fq 'note: The first definition is here.' "$storage/log" &&
            grep -Eq '^  --> .*first.ab:2:' "$storage/log" || { cat "$storage/log" >&2; exit 1; }
    done
done
cat > "$storage/repeat.ab" <<'ABLA'
import "abla/unsafe/memory/raw"
trusted fun cell(): int = nativeInternalSectionBytes("A", "sharedCell", ".a", 1)
fun main: int = if (cell() == cell()) 0 else 1
ABLA
"$compiler" check "$storage/repeat.ab"
for mode in fast release; do
    flags=()
    if [[ $mode == fast ]]; then flags=(--fast); fi
    "$compiler" build ${flags[@]+"${flags[@]}"} "$storage/repeat.ab" -o "$storage/repeat"
    "$storage/repeat"
done

# Each instance has its own analysis identity, but the definition is at
# one site in the generic's file, including when imported by another file.
cat > "$storage/table.ab" <<'ABLA'
import "abla/unsafe/memory/raw"
trusted fun <T> table(value: T): int = nativeInternalSectionU32s([5], "tableWords", ".words")
ABLA
for scope in local imported; do
    if [[ $scope == local ]]; then
        cp "$storage/table.ab" "$storage/instances.ab"
    else
        echo 'import "./table.ab"' > "$storage/instances.ab"
    fi
    echo 'fun main: int = if (table(1) == table("text")) 0 else 1' >> "$storage/instances.ab"
    "$compiler" check "$storage/instances.ab"
    for mode in 'build --fast' build; do
        "$compiler" $mode "$storage/instances.ab" -o "$storage/instances"
        "$storage/instances"
    done
done

# A symbol lookup can precede its definition in emission order, including
# inside one function. Exercise both module initializers and function bodies.
cat >"$storage/link.ab" <<'ABLA'
import "abla/unsafe/memory/raw"
val before = nativeLinkerSymbolAddress("forward_cell")
val allocated = nativeLinkedStaticAllocate(8, "forward_cell")
val second = nativeLinkedStaticAllocate(8, "second_cell")
trusted fun main: int {
    val after = nativeLinkerSymbolAddress("second_cell")
    val local = nativeLinkerSymbolAddress("inside_cell")
    val address = nativeLinkedStaticAllocate(8, "inside_cell")
    if (before != allocated || second != after || local != address) return 1
    ablaUnsafeStoreI64(nativePointerFromAddress(local), 123)
    ablaUnsafeStoreI64(nativePointerFromAddress(allocated), 456)
    if (ablaUnsafeLoadI64(nativePointerFromAddress(address)) != 123) return 2
    if (ablaUnsafeLoadI64(nativePointerFromAddress(before)) != 456) return 3
    if (ablaUnsafeLoadI64(nativePointerFromAddress(after)) != 0) return 4
    0
}
ABLA
"$compiler" run "$storage/link.ab"
for mode in 'build --fast' build; do
    "$compiler" $mode "$storage/link.ab" -o "$storage/link"
    "$storage/link"
done

# A data placeholder must not rename a runtime call to strlen.1 either.
if [[ $(uname -s) == Linux ]]; then
    cat > "$storage/strlen.ab" <<'ABLA'
import "abla/io"
import "abla/unsafe/memory/raw"
trusted fun main: void {
    val addr = nativeLinkerSymbolAddress("strlen")
    println(if (addr != 0) "found" else "missing")
}
ABLA
    [[ $("$compiler" run "$storage/strlen.ab") == found ]] || exit 1
    for mode in 'build --fast' build; do
        "$compiler" $mode "$storage/strlen.ab" -o "$storage/strlen"
        [[ $("$storage/strlen") == found ]] || exit 1
    done
fi

# A # name is evaluated once. Its final spelling obeys the same rules as
# literal definitions even when only one side was computed.
for pair in computed-first computed-second both reserved; do
    first='"sharedCell"'
    second='"sharedCell"'
    if [[ $pair == both || $pair == computed-first ]]; then first='#firstName()'; fi
    if [[ $pair == both || $pair == computed-second ]]; then second='#secondName()'; fi
    if [[ $pair == reserved ]]; then second='#reservedName()'; fi
    cat > "$storage/first.ab" <<ABLA
import "abla/unsafe/memory/raw"
fun firstName(): string = "shared" + "Cell"
val first = nativeInternalSectionBytes("A", $first, ".a", 1)
ABLA
    cat > "$storage/second.ab" <<ABLA
import "./first.ab"
import "abla/unsafe/memory/raw"
fun secondName(): string = "sharedCell"
fun reservedName(): string = "__bootstrap" + "_globals"
val other = nativeLinkedStaticAllocate(8, $second)
fun main: int = if (first == other) 1 else 0
ABLA
    for mode in check run 'build --fast' build; do
        tier=auto
        if [[ $mode == check ]]; then tier=interp; fi
        if [[ $mode == run ]]; then tier=jit; fi
        status=0
        ABLA_COMPILE_EVAL=$tier "$compiler" $mode "$storage/second.ab" >"$storage/log" 2>&1 || status=$?
        if [[ $status != 1 ]] || ! grep -Eq '^  --> .*second.ab:5:43$' "$storage/log"; then
            echo "wrong site or status $status: $pair $mode" >&2
            cat "$storage/log" >&2
            exit 1
        fi
        if [[ $pair == reserved ]]; then
            grep -Fq 'This name is reserved for the compiler' "$storage/log" || exit 1
        else
            grep -Fq 'This link name already defines storage' "$storage/log" &&
                grep -Fq 'note: The first definition is here.' "$storage/log" &&
                grep -Eq '^  --> .*first.ab:3:45$' "$storage/log" || { cat "$storage/log" >&2; exit 1; }
        fi
    done
done

# One spelling from two instances at a single site is still one definition.
cat > "$storage/first.ab" <<'ABLA'
import "abla/unsafe/memory/raw"
fun firstName(): string = "shared" + "Cell"
trusted fun <T> storageFor(t: T): int = nativeInternalSectionBytes("A", #firstName(), ".a", 1)
ABLA
cat > "$storage/second.ab" <<'ABLA'
import "./first.ab"
fun main: int = if (storageFor(1) == storageFor("two")) 0 else 1
ABLA
"$compiler" check "$storage/second.ab"
for mode in 'build --fast' build; do
    "$compiler" $mode "$storage/second.ab" -o "$storage/second"
    "$storage/second"
done
