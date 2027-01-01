#!/usr/bin/env bash
# A store after an unsupported instruction used to crash the compiler.
# Refuse the bad argument before lowering, even with that store present.
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS # Exercise both native lowering modes, including the optimized readback.

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/backend-unsupported-stops"
rm -rf "$output_directory"
mkdir -p "$output_directory"
fixture="$project_root/tests/cases/backend-unsupported-stops/main.ab"
err="$output_directory/err"

# Section alignment, like static capacity, needs a constant.
sed 's/nativeStaticAllocate(text.size + 1)/nativeInternalSectionBytes("x", "test_cell", ".data.test", text.size)/' \
    "$fixture" > "$output_directory/section.ab"
sed 's/nativeStaticAllocate(text.size + 1)/nativeStaticAllocate(2147483648)/' \
    "$fixture" > "$output_directory/large.ab"

# The declaration still takes an int or a string, but static data needs a
# constant at the use. Check and both builds must point at that argument.
storage_refused() {
    local source=$1 code=$2 place=$3 phrase=$4 mode status
    for mode in check fast build; do
        local args=(build "$source" --no-cache -o "$output_directory/main")
        if [[ $mode == check ]]; then args=(check "$source" --no-cache); fi
        if [[ $mode == fast ]]; then args+=(--fast); fi
        status=0
        "$compiler" "${args[@]}" >"$output_directory/out" 2>"$err" || status=$?
        if [[ $status != 1 || $(grep -c '^error\[' "$err") != 1 ]] ||
            ! grep -Fq "error[$code]: $phrase" "$err" ||
            ! grep -Fq "  --> ${5:-$source}:$place" "$err" ||
            ! grep -Fq '1 semantic, 0 IR, 1 total error(s)' "$err"; then
            echo "$mode $source: expected $code at $place (exit $status)" >&2
            cat "$err" >&2
            exit 1
        fi
    done
}
for source in "$fixture" "$output_directory/large.ab"; do
    storage_refused "$source" E_STATIC_CAPACITY 7:35 'Static storage needs a constant capacity of at most 2147483647 bytes.'
done
storage_refused "$output_directory/section.ab" E_LLVM_INSTRUCTION_UNSUPPORTED 7:73 'Use a constant alignment'
operand() {
    local prefix=$1 rest=$2
    printf '%s\n' 'import "abla/unsafe/memory/raw"' 'import "abla/io"' \
        "trusted fun f(s: string): int = $prefix$rest" 'trusted fun main: int = f("x")' >"$output_directory/argument.ab"
    storage_refused "$output_directory/argument.ab" "$3" "3:$((33 + ${#prefix}))" "$4"
}
operand 'nativeStaticBytes(' 's)' E_IR_FUNCTION_VERIFICATION 'Pass a string literal'
operand 'nativeThreadLocalBytes(' 's)' E_IR_FUNCTION_VERIFICATION 'Pass a string literal'
operand 'nativeStaticMutableU32s(' '[])' E_IR_FUNCTION_VERIFICATION 'Pass a nonempty array literal'
operand 'nativeStaticU32s([' 'readLine().size])' E_LLVM_STATIC_INITIALIZER 'A static word'
operand 'nativeInternalSectionU32s([1], ' 's, ".data.test")' E_IR_FUNCTION_VERIFICATION 'Pass a nonempty string literal'
operand 'nativeLinkedStaticAllocate(8, ' 's)' E_LLVM_INSTRUCTION_UNSUPPORTED 'Pass a nonempty string literal'
operand 'nativeInternalSectionBytes("x", "cell", ".data.test", ' '3)' E_LLVM_INSTRUCTION_UNSUPPORTED 'Use a constant alignment'
# A static table cannot take a word from its caller, even if all callers pass literals.
word_parameter() {
    local prefix="fun table(amount: int): int = $1" source="$output_directory/word.ab"
    printf '%s\n' 'import "abla/unsafe/memory/raw"' "${prefix}amount$2" \
        'fun main { table(5); table(9) }' >"$source"
    storage_refused "$source" "$3" "2:$((${#prefix} + 1))" \
        'A static word must be known at compile time. Parameter `amount` is supplied at runtime.'
}
word_parameter 'nativeStaticU32s([' '])' E_LLVM_STATIC_INITIALIZER
word_parameter 'nativeStaticMutableU32s([5, 1 + ' '])' E_LLVM_STATIC_INITIALIZER
word_parameter 'nativeInternalSectionU32s([' '], "words", ".words")' E_LLVM_INSTRUCTION_UNSUPPORTED
# The exported entry can be called without specialization, so amount is a runtime input there.
prefix='fun exported(const amount: int): int = nativeStaticU32s(['
printf '%s\n' 'import "abla/unsafe/memory/raw"' '@export("exportedWord")' "${prefix}amount])" \
    'fun main {}' >"$output_directory/exported.ab"
storage_refused "$output_directory/exported.ab" E_LLVM_STATIC_INITIALIZER "3:$((${#prefix} + 1))" \
    'A static word must be known at compile time. Parameter `amount` is supplied at runtime.'

# The retained template is checked too. Only the const parameter has a known word in each copy.
cat >"$output_directory/known.ab" <<'AB'
import "abla/unsafe/memory/raw"
import "abla/io"
val unrelated = 31
val known = 8
fun nine(): int = 9
val folded = #nine()
val combined = known * 2 + folded
fun table(unused: int, const amount: int): int = nativeStaticU32s([amount])
fun first(): int = nativeStaticU32s([known])
fun second(): int {
    if (unrelated != 31) return 0
    return nativeStaticMutableU32s([combined, folded, known])
}
trusted fun word(at: int): int = ablaUnsafeLoadU32(nativePointerFromAddress(at))
fun main {
    if (!verifySites() || word(first()) != 8) return
    val data = second()
    if (data == 0 || word(data) != 25 || word(data + 4) != 9 || word(data + 8) != 8) return
    if (nativeStaticAllocate(combined) == 0) return
    println("${word(table(0, 5))} ${word(table(0, 9))}")
}
AB
# Direct # values reach the intrinsic after evaluation. Exercise section
# and linker names on ELF, alongside a table word and a TLS initializer.
if [[ $(uname -s) == Linux ]]; then
    cat >>"$output_directory/known.ab" <<'AB'
fun image(): string = "Z"
fun symbol(): string = "probe_cell"
fun section(): string = ".probe_data"
fun externalName(): string = "environ"
fun number(): int = 8
trusted fun verifySites(): bool {
    val tls = nativeThreadLocalBytes(#image())
    val data = nativeInternalSectionBytes(#image(), #symbol(), #section(), known)
    val address = nativeLinkerSymbolAddress(#externalName())
    val words = nativeInternalSectionU32s([folded], "test_words", ".probe_words")
    return address != 0 && data % 8 == 0 && word(words) == 9 && word(nativeStaticU32s([#number()])) == 8 &&
        ablaUnsafeLoadU8(nativePointerFromAddress(tls)) == 90 &&
        ablaUnsafeLoadU8(nativePointerFromAddress(data)) == 90
}
AB
else
    echo 'fun verifySites(): bool = true' >>"$output_directory/known.ab"
fi
"$compiler" check "$output_directory/known.ab"
for mode in fast build run; do
    if [[ $mode == run ]]; then
        actual=$("$compiler" run "$output_directory/known.ab")
    else
        options=()
        if [[ $mode == fast ]]; then options+=(--fast); fi
        "$compiler" build "$output_directory/known.ab" ${options[@]+"${options[@]}"} -o "$output_directory/known"
        actual=$("$output_directory/known")
    fi
    [[ $actual == '5 9' ]] || { echo "static const words ($mode): got $actual" >&2; exit 1; }
done

# No fallback through a local (including one shadowing a val), a var or a runtime initializer.
for value in shadow mutable computed; do
    cat >"$output_directory/reject.ab" <<AB
import "abla/unsafe/memory/raw"
val shadow = 8
var mutable = 9
fun runtime(): int = 10
val computed = runtime()
fun table(): int {
    val shadow = 11
    return nativeStaticU32s([$value])
}
fun main: int = if (table() != 0) 0 else 1
AB
    storage_refused "$output_directory/reject.ab" E_LLVM_STATIC_INITIALIZER 8:30 'A static word cannot depend on runtime data.'
done

# The retained template sees a parameter, but each called copy has its
# own literal capacity and alignment. Use distinct ELF names per copy.
if [[ $(uname -s) == Linux ]]; then
    cat >"$output_directory/sizes.ab" <<'AB'
import "abla/unsafe/memory/raw"
trusted fun verify(at: int, n: int): bool {
    if (at == 0) return false
    val last = nativePointerFromAddress(at + n - 1)
    if (ablaUnsafeLoadU8(last) != 0) return false
    ablaUnsafeStoreU8(last, n)
    return ablaUnsafeLoadU8(last) == n
}
trusted fun sizes(const n: int): bool {
    if (!verify(nativeStaticAllocate(n), n)) return false
    if (n == 8) {
AB
    for id in small large; do
        if [[ $id == large ]]; then echo '    } else {' >>"$output_directory/sizes.ab"; fi
        cat >>"$output_directory/sizes.ab" <<AB
        val data = nativeInternalSectionBytes("Z", "image_$id", ".probe_$id", n)
        val a = nativeSectionLinkedThreadLocalAllocate(n, "tls_$id", ".tbss.a_$id", n)
        val b = nativeInternalSectionThreadLocalAllocate(n, "local_$id", ".tbss.b_$id", n)
        return data % n == 0 && ablaUnsafeLoadU8(nativePointerFromAddress(data)) == 90 &&
            a % n == 0 && b % n == 0 && verify(a, n) && verify(b, n) &&
            verify(nativeLinkedThreadLocalAllocate(n, "thread_$id"), n) &&
            verify(nativeLinkedStaticAllocate(n, "linked_$id"), n) &&
            verify(nativeInternalLinkedStaticAllocate(n, "internal_$id"), n)
AB
    done
    cat >>"$output_directory/sizes.ab" <<'AB'
    }
}
trusted fun main: int = if (sizes(8) && sizes(16)) 0 else 1
AB
    "$compiler" check "$output_directory/sizes.ab"
    "$compiler" run "$output_directory/sizes.ab"
    for mode in fast build; do
        options=()
        if [[ $mode == fast ]]; then options+=(--fast); fi
        "$compiler" build "$output_directory/sizes.ab" ${options[@]+"${options[@]}"} -o "$output_directory/sizes"
        "$output_directory/sizes"
    done
fi

# A read from a runtime string must be diagnosed at the argument even
# through a numeric conversion, for words, sizes and alignments alike.
operand 'nativeStaticU32s([' 'int(s[0])])' E_LLVM_STATIC_INITIALIZER 'A static word'
operand 'nativeStaticAllocate(' 'int(s[0]))' E_STATIC_CAPACITY 'Static storage needs'
operand 'nativeInternalSectionBytes("x", "cell", ".data.test", ' 'int(s[0]))' E_LLVM_INSTRUCTION_UNSUPPORTED 'Use a constant alignment'
operand 'nativeLinkedStaticAllocate(' 'int(s[0]), "sharedCell")' E_LLVM_INSTRUCTION_UNSUPPORTED 'Static storage needs'

# A private val resolves in its own module even if the other module is
# imported first. Remove only the runtime use to exercise the constant.
cat >"$output_directory/fixed.ab" <<'AB'
import "abla/unsafe/memory/raw"
private val amount = 37
fun fixed(): int = nativeStaticU32s([amount])
AB
for order in 'fixed dynamic' 'dynamic fixed'; do
    for module in $order; do echo "import \"./$module.ab\""; done >"$output_directory/pair.ab"
    cat >>"$output_directory/pair.ab" <<'AB'
import "abla/unsafe/memory/raw"
trusted fun main: int = if (ablaUnsafeLoadU32(nativePointerFromAddress(fixed())) == 37 && dynamic() == 19) 0 else 1
AB
    cat >"$output_directory/dynamic.ab" <<'AB'
import "abla/unsafe/memory/raw"
fun value(): int = 19
private val amount = value()
fun dynamic(): int = nativeStaticU32s([amount])
AB
    storage_refused "$output_directory/pair.ab" E_LLVM_STATIC_INITIALIZER 4:40 'A static word' "$output_directory/dynamic.ab"
    printf '%s\n' 'fun value(): int = 19' 'private val amount = value()' 'fun dynamic(): int = amount' >"$output_directory/dynamic.ab"
    "$compiler" check "$output_directory/pair.ab"
    for mode in 'build --fast' build; do
        "$compiler" $mode "$output_directory/pair.ab" -o "$output_directory/pair"
        "$output_directory/pair"
    done
done
for table in '[37, 80]' '"%P"'; do
    printf '%s\n' 'import "abla/unsafe/memory/raw"' "val TABLE = $table" \
        'fun cell(): int = nativeStaticU32s([TABLE[0]])' 'fun main: int = cell()' >"$output_directory/index.ab"
    storage_refused "$output_directory/index.ab" E_LLVM_STATIC_INITIALIZER 3:37 'A static word'
done

# Keep constant expressions and a sum of literal byte strings.
cat >"$output_directory/constants.ab" <<'AB'
import "abla/unsafe/memory/raw"
val words = nativeStaticU32s([1, 2])
trusted fun main: int {
    val empty = nativePointerFromAddress(nativeThreadLocalBytes(""))
    val image = nativePointerFromAddress(nativeThreadLocalBytes("a" + "b"))
    if (ablaUnsafeLoadU8(empty) != 0 || ablaUnsafeLoadU8(image) != 97 ||
        ablaUnsafeLoadU8(nativePointerFromAddress(nativePointerAddress(image) + 1)) != 98) return 1
    nativeStaticAllocate(4 * 8)
    nativeStaticBytes("a" + "b")
    return 0
}
AB
"$compiler" build "$output_directory/constants.ab" --offline -o "$output_directory/constants"
"$output_directory/constants"

# An intrinsic of another target is one ordinary error at its call.
printf 'import "abla/unsafe/xtensa"\n\n@export("probe")\ntrusted fun probe: void {\n    nativeXtensaDelayCycles(8)\n}\n\nfun main: int = 0\n' \
    > "$output_directory/target.ab"
for mode in "" "--fast"; do
    status=0
    "$compiler" build "$output_directory/target.ab" ${mode:+"$mode"} --no-cache -o "$output_directory/main" \
        > "$output_directory/out" 2> "$err" || status=$?
    if [[ $status != 1 ]] || [[ $(grep -c '^error\[' "$err") != 1 ]] ||
        ! grep -Fq 'error[E_TARGET_INTRINSIC]: `nativeXtensaDelayCycles` needs an Xtensa target' "$err" ||
        ! grep -Fq "  --> $output_directory/target.ab:5:5" "$err"; then
        echo "expected one E_TARGET_INTRINSIC at 5:5 ($mode), got status $status" >&2
        cat "$err" >&2
        exit 1
    fi
done
# A bad instruction can still produce an object. Never publish or run it.
cat >"$output_directory/invalid-asm.ab" <<'AB'
import "abla/io"
trusted noescape extern:"inline-assembly" fun op(template: string, constraints: string): void
trusted fun main {
    println("executed")
    op("no_such_operation", "")
}
AB
for mode in run cached fast build; do
    args=(run "$output_directory/invalid-asm.ab")
    if [[ $mode == fast || $mode == build ]]; then
        args=(build "$output_directory/invalid-asm.ab" -o "$output_directory/invalid-asm")
        if [[ $mode == fast ]]; then args+=(--fast); fi
    fi
    status=0
    "$compiler" "${args[@]}" >"$output_directory/out" 2>"$err" || status=$?
    if [[ $status != 1 ||
        -s $output_directory/out || -e $output_directory/invalid-asm || -e $output_directory/invalid-asm.abi.json ]] ||
        ! grep -Fq 'no_such_operation' "$err"; then
        echo "invalid assembly ($mode): status $status" >&2
        cat "$err" >&2
        exit 1
    fi
done

"$project_root/tools/test-optimized-emission.sh" "$compiler"

# A warning must remain visible, and must not prevent execution. A program from
# an earlier run of this test would start without assembling it again.
sed 's/no_such_operation/.warning \\"assembly warning\\"/' "$output_directory/invalid-asm.ab" >"$output_directory/warn.ab"
# The static compiler generates the code in several processes when it has several jobs.
for jobs in 1 4; do
    ABLA_CODEGEN_JOBS=$jobs ABLA_CACHE_DIR="$output_directory/warn-cache-$jobs" "$compiler" run "$output_directory/warn.ab" >"$output_directory/out" 2>"$err"
    if ! grep -Fxq executed "$output_directory/out" || [[ $(grep -Fc 'warning: <inline asm>' "$err") != 1 ]]; then
        echo "expected one assembly warning and a running program with $jobs code generation jobs" >&2
        cat "$err" >&2
        exit 1
    fi
done

# A function value can be called, but the dispatcher needs the named
# declaration to emit its interrupt entry point.
for handler in 'alias' 'globalHandler' 'p' 'if (true) irq else irq2' '{ -> return }'; do
    prefix='trusted fun address(p: Fn() -> void): u32 { val alias = irq; nativeXtensaInterruptHandlerAddress('
    printf '%s\n' 'import "abla/unsafe/xtensa"' 'fun irq(): void { return }' 'fun irq2(): void { return }' \
        'val globalHandler = irq' "$prefix$handler) }" 'fun main: int = 0' >"$output_directory/alias.ab"
    storage_refused "$output_directory/alias.ab" E_IR_FUNCTION_VERIFICATION "5:$((${#prefix} + 1))" \
        'Pass the name of a top-level function with no arguments and a void result directly'
done

echo "backend unsupported stops: ok"
