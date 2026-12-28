#!/usr/bin/env bash
# The extension prelude (src/prelude.ab; docs/language.md "Methods of built-in types need no import"): the library's extension functions on
# built-in types resolve without an import. The 42 names run in tests/cases/modules/prelude-extensions.ab (with interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt); here: the rest of the rules, each built as a program of its own.
#   - a call with no import builds and gives the same code as the call with the import (the same modules are loaded)
#   - another name of the module still needs its import (the refusal names abla/text), and so does println
#   - a module that does not import the module of a call gets it too, in a strict package (the check is for names, not for these)
#   - an extension function of the program's own, of the same receiver and parameters, wins, in the module that calls it, in another module and
#     with the import (which was symbol.duplicate); an overload of other parameters leaves both (with the import: the name is the program's own, so the prelude does not search for it)
#   - a class's own method of the name works, and a name a class of the program declares too is not searched for in the prelude (the call needs its import)
#   - an unused import is reported
# Usage: tools/test-prelude.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work="$root/build/prelude"
rm -rf "$work"
mkdir -p "$work"
cd "$work"

fail() { echo "prelude: $1" >&2; exit 1; }

# The extension prelude brings in abla/text and its dependency abla/tuple.
# Their free names stay in those modules. Exercise both meanings in one program.
returns42() {
    local status=0
    "$compiler" run "$1.ab" --fast --offline > "$1.log" 2>&1 || status=$?
    [[ $status == 42 ]] || { cat "$1.log" >&2; fail "$1 exited $status"; }
}
cat > own-tuples.ab <<'EOS'
class Pair(val left: int, val right: int)
class Triple(val left: int, val right: int)
fun main: int {
    val p = Pair(40, 0)
    val t = Triple(2, 0)
    if ("a".endsWith("a")) p.left + t.left else 0
}
EOS
returns42 own-tuples
cat > generic-pair.ab <<'EOS'
class Pair<A, B>(val left: A, val right: B)
fun main: int {
    val mine = Pair(40, 1)
    val split = "xx:y".splitOnce(":") ?? return 0
    mine.left + split.first.size
}
EOS
returns42 generic-pair
cat > own-text.ab <<'EOS'
class Utf8Info(val answer: int)
fun utf8SequenceLength(lead: int): int = 40
fun main: int = Utf8Info(utf8SequenceLength(65)).answer + "ab".codePointCount()
EOS
returns42 own-text
cat > own-types.ab <<'EOS'
type Pair = int
interface Triple { fun answer(): Pair }
class Value : Triple { fun answer(): Pair = Pair(42) }
fun read(t: Triple): int = int(t.answer())
fun main: int = if ("a".endsWith("a")) read(Value()) else 0
EOS
returns42 own-types
echo 'class Pair(val left: int, val right: int)' > pair-lib.ab
cat > other-file.ab <<'EOS'
import "./pair-lib.ab"
fun main: int = if ("a".endsWith("a")) Pair(42, 0).left else 0
EOS
returns42 other-file
cat > aliased-pair.ab <<'EOS'
import "./pair-lib.ab" as mine
fun main: int = if ("a".endsWith("a")) mine.Pair(42, 0).left else 0
EOS
returns42 aliased-pair
{ echo 'import "abla/tuple"'; cat own-tuples.ab; } > explicit-tuple.ab
returns42 explicit-tuple
cat > hidden-pair.ab <<'EOS'
fun main: int = if ("a".endsWith("a")) Pair(42, 0).first else 0
EOS
if "$compiler" --emit-llvm hidden-pair.ab > /dev/null 2> hidden-pair.err; then fail "the prelude exposed Pair"; fi
grep -q E_NAME_NOT_IMPORTED hidden-pair.err || fail "missing import diagnostic for Pair"
# The hidden Pair must neither supply a field nor leak a module prefix into errors.
cat > wrong-field.ab <<'EOS'
class Pair(val left: int, val right: int)
fun main: int {
    val p = Pair(40, 2)
    if ("x".endsWith("x")) p.first else 0
}
EOS
if "$compiler" --emit-llvm wrong-field.ab > /dev/null 2> wrong-field.err; then fail "own Pair acquired the library field"; fi
grep -Fq '`Pair` has no visible field called `first`' wrong-field.err || fail "the diagnostic lost the name Pair"

# One program: build it, run it, its output must be $3 (the file is the program's $2 lines).
runs() {
    local name=$1 expected=$2
    "$compiler" build "$name.ab" -o "$name.bin" > "$name.build" 2>&1 || { sed -n '1,12p' "$name.build" >&2; fail "$name did not build"; }
    local got
    got=$("./$name.bin" 2>&1) || true
    [[ $got == "$expected" ]] || { echo "got: $got" >&2; fail "$name printed something else than: $expected"; }
}

cat > plain.ab <<'EOS'
import "abla/io"

fun main: int {
    println("  x ".trim())
    0
}
EOS
runs plain x
cat > imported.ab <<'EOS'
import "abla/io"
import "abla/text"

fun main: int {
    println("  x ".trim())
    0
}
EOS
runs imported x
if grep -q W_UNUSED_IMPORT imported.build; then fail "an import the call uses is reported as unused"; fi
"$compiler" build --emit-llvm plain.ab > plain.ll 2> /dev/null || "$compiler" --emit-llvm plain.ab > plain.ll 2> /dev/null || true
"$compiler" build --emit-llvm imported.ab > imported.ll 2> /dev/null || "$compiler" --emit-llvm imported.ab > imported.ll 2> /dev/null || true
if [[ -s plain.ll && -s imported.ll ]]; then
    [[ $(wc -l < plain.ll) -eq $(wc -l < imported.ll) ]] || fail "the call without the import loads other modules than the call with it"
fi

# A call on the line of its function: in the body, in a block, in a default value and in an extension function of another name.
cat > one-line.ab <<'EOS'
import "abla/io"

fun size: int = " a ".trim().size
fun value(m: Map<string, int>): int = m.getOrDefault("a", 7)
fun block(text: string): string { return text.uppercase() }
fun fallback(text: string = " b ".trim()): string = text
fun string.loud: string = this.uppercase()

fun main: int { println("${size()} ${value(Map<string, int>())} ${block("x")} ${fallback()} ${"y".loud()}"); return 0 }
EOS
runs one-line "1 7 X b Y"

# An extension function of the program's own on one line still wins, with a call of the same name in its body's strings and a generic receiver.
cat > one-line-own.ab <<'EOS'
import "abla/io"

fun string.trim(): string = "own of .trim()"
fun <T> array<T>.removeLast(): int = this.size + 40

fun main: int { println("${" x ".trim()} ${[1, 2].removeLast()}"); return 0 }
EOS
runs one-line-own "own of .trim() 42"

# Another name of the module, and println, still need theirs.
cat > other-name.ab <<'EOS'
import "abla/io"

fun main: int {
    println(textJoin(["a", "b"], "-"))
    0
}
EOS
if "$compiler" build other-name.ab -o other-name.bin > other-name.build 2>&1; then fail "textJoin was found without import \"abla/text\""; fi
grep -q "abla/text" other-name.build || { sed -n "1,8p" other-name.build >&2; fail "textJoin without its import is not refused with a word of abla/text"; }
cat > no-io.ab <<'EOS'
fun main: int {
    println("  x ".trim())
    0
}
EOS
if "$compiler" build no-io.ab -o no-io.bin > no-io.build 2>&1; then fail "println was found without import \"abla/io\""; fi
grep -q 'println' no-io.build || fail "println without its import: no word of it in the refusal"

# Two modules of a strict package: the one that calls has no import of abla/text and the other has.
mkdir -p strict
cat > strict/abla.toml <<'EOS'
visibility = "imports"
EOS
cat > strict/helper.ab <<'EOS'
import "abla/text"

fun shout(text: string): string = text.uppercase()
EOS
cat > strict/main.ab <<'EOS'
import "abla/io"
import "./helper.ab"

fun main: int {
    println(shout("  x ".trim()))
    0
}
EOS
cd strict
"$compiler" build main.ab -o main.bin > main.build 2>&1 || { sed -n '1,12p' main.build >&2; fail "a strict module did not get the prelude's trim"; }
[[ $(./main.bin) == X ]] || fail "the strict module's program printed another thing"
cd ..

# The program's own extension wins: in the calling module, from another module, and with the import.
cat > own.ab <<'EOS'
import "abla/io"

fun string.trim(): string = "mine"

fun main: int {
    println("  x ".trim())
    println("  x ".trimStart())
    0
}
EOS
runs own $'mine\nx '
cat > own-imported.ab <<'EOS'
import "abla/io"
import "abla/text"

fun string.trim(): string = "mine"

fun main: int {
    println("  x ".trim())
    0
}
EOS
runs own-imported mine
grep -q 'W_UNUSED_IMPORT' own-imported.build || fail "an import nothing uses is not reported"
cat > own-other.ab <<'EOS'
import "abla/io"
import "./own-helper.ab"

fun main: int {
    println("  x ".trim())
    0
}
EOS
cat > own-helper.ab <<'EOS'
fun string.trim(): string = "theirs"
EOS
runs own-other theirs
cat > own-overload.ab <<'EOS'
import "abla/io"
import "abla/text"

fun string.trim(extra: string): string = "mine" + extra

fun main: int {
    println("  x ".trim())
    println("  x ".trim("!"))
    0
}
EOS
runs own-overload $'x\nmine!'
cat > own-array.ab <<'EOS'
import "abla/io"
import "abla/text"

fun array<int>.contains(element: int): bool = true

fun main: int {
    println("${[1, 2].contains(9)} ${"abc".contains("b")}")
    0
}
EOS
runs own-array 'true true'
cat > member.ab <<'EOS'
import "abla/io"

class Box(val text: string) {
    fun trim(): string = "box " + this.text
}

fun main: int {
    println(Box("t").trim())
    0
}
EOS
runs member 'box t'
# A name that a class of the program declares too is not searched for in the prelude: the call needs its import, as before.
cat > ambiguous.ab <<'EOS'
import "abla/io"

class Box(val text: string) {
    fun trim(): string = this.text
}

fun main: int {
    println(Box("t").trim())
    println("  x ".trim())
    0
}
EOS
if "$compiler" build ambiguous.ab -o ambiguous.bin > ambiguous.build 2>&1; then fail "a name a class declares was searched for in the prelude"; fi
grep -q 'import "abla/text"' ambiguous.build || { sed -n '1,8p' ambiguous.build >&2; fail "the refusal of an ambiguous name does not name the import"; }
# A name another library module declares too (Path.entries of abla/fs) is not searched for where that module is loaded: a Map's entries needs abla/map there.
cat > ambiguous-library.ab <<'EOS'
import "abla/io"
import "abla/fs"

fun main: int {
    val counts = Map<string, int>()
    counts.set("a", 1)
    println("${counts.entries().size}")
    0
}
EOS
if "$compiler" build ambiguous-library.ab -o ambiguous-library.bin > ambiguous-library.build 2>&1; then fail "a name abla/fs declares too was searched for in the prelude"; fi
grep -q 'E_SEMANTIC' ambiguous-library.build || { sed -n '1,8p' ambiguous-library.build >&2; fail "a library-ambiguous name is not refused as a missing member"; }
# A call inside a string's interpolation is found (the scan reads tokens, not text).
cat > interpolated.ab <<'EOS'
import "abla/io"

fun main: int {
    println("<${"  x ".trim()}> ${[3, 1, 2].sorted()[0]}")
    0
}
EOS
runs interpolated '<x> 1'
echo "prelude: calls without an import, own declarations winning and the strict rules hold"
