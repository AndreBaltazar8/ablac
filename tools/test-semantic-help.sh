#!/usr/bin/env bash
# Everyday semantic errors come with a `help:` line, under the machine-readable line they always had (sema.ab:
# bootstrapEverydayHelp, suggestVisibleName, memberCandidates): a mismatched argument, result, assignment or initializer
# names both types and the usual conversion; a wrong argument count, a constructor argument and a mixed array literal
# say what is wrong; a misspelled function, local, method or field suggests the one close name code here can reach.
# For fields a tie gives up to three options and a distant name gets examples. Suggestions never include a name
# strict imports hide from the module (tests/cases/semantic-help/hidden.ab: helperOne is declared in a module it
# doesn't import).
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case "$compiler" in /*) ;; */*) compiler="$project_root/$compiler" ;; esac
output_directory="$project_root/build/semantic-help"
mkdir -p "$output_directory"

build() { # case: builds tests/cases/semantic-help/<case>.ab, which must fail, into <case>.log
    if "$compiler" --diagnostic-format=legacy build "$project_root/tests/cases/semantic-help/$1.ab" -o "$output_directory/$1" --fast \
        > "$output_directory/$1.log" 2>&1; then
        echo "semantic-help: tests/cases/semantic-help/$1.ab built; it is all mistakes" >&2
        exit 1
    fi
}
expect() { # case line
    grep -qxF "$2" "$output_directory/$1.log" || {
        echo "semantic-help: $1: no line \"$2\"" >&2
        cat "$output_directory/$1.log" >&2
        exit 1
    }
}
absent() { # case text
    if grep -qF "$2" "$output_directory/$1.log"; then
        echo "semantic-help: $1: \"$2\" should not be there" >&2
        cat "$output_directory/$1.log" >&2
        exit 1
    fi
}

# Human headings use the written name. Detail records still identify
# the selected overload and a literal user suffix survives.
cat >"$output_directory/overloaded.ab" <<'ABLA'
import "abla/result"
import "abla/process"
fun command(): Result<int> = 4
fun rate(n: int = "bad"): int = n
fun rate(text: string): int = text.size
fun kept__i64(n: int): int = "x"
class Box {
    fun size(x: int): int = "x"
    fun size(s: string): int = s.size
}
fun main { val x = command() }
ABLA
if "$compiler" check "$output_directory/overloaded.ab" >"$output_directory/overloaded.log" 2>&1; then
    echo "semantic-help: invalid overloads accepted" >&2
    exit 1
fi
expect overloaded 'error[E_SEMANTIC]: `command` must return `Result<int>`, but its result is `int`.'
expect overloaded 'detail: function.result:command__:Result<i64>:i64'
expect overloaded 'error[E_SEMANTIC]: The default for parameter `n` of `rate` must be `int`, but is `string`.'
expect overloaded 'error[E_SEMANTIC]: `Box.size` must return `int`, but its result is `string`.'
expect overloaded 'error[E_SEMANTIC]: `kept__i64` must return `int`, but its result is `string`.'

cat >"$output_directory/result-ok.ab" <<'ABLA'
import "abla/result"
fun value(): Result<int> = ok(4)
fun next(n: int): Result<int> = ok(n + 1)
fun main {}
ABLA
cat >"$output_directory/own-ok.ab" <<'ABLA'
fun ok(): int = 0
fun main: int = ok(4)
ABLA
for example in result-ok own-ok; do
    if "$compiler" check "$output_directory/$example.ab" >"$output_directory/$example.log" 2>&1; then
        echo "semantic-help: $example accepted" >&2
        exit 1
    fi
    expect "$example" 'error[E_SEMANTIC]: `ok` expects no arguments, but this call supplies 1.'
done
expect result-ok 'help: `ok()` is for `Result<void>`. To return a value, write `Ok(4)`.'
expect result-ok 'help: `ok()` is for `Result<void>`. To return a value, write `Ok(n + 1)`.'
absent own-ok 'Result<void>'
sed 's/ = ok(/ = Ok(/' "$output_directory/result-ok.ab" >"$output_directory/result-fixed.ab"
"$compiler" check "$output_directory/result-fixed.ab"

# Generic fallbacks belong to their own error. A more specific spelling or import hint replaces them.
cat >"$output_directory/fallback.ab" <<'ABLA'
class Box<T>(val value: T)
fun missingValue(): int = absentValue
fun missingCall(): int = absentFunction()
fun missingMethod(box: Box<int>): int = box.absentMethod()
fun compare(x: int?): bool = x == "text"
fun order(a: Box<int>, b: Box<int>): bool = a < b
fun choose(x: int): int = if (x) 1 else 0
fun first(x: int): bool = x && true
fun last(x: string): bool = false || x
fun main: int = 0
ABLA
cat >"$output_directory/arguments.ab" <<'ABLA'
class Box<T>(val item: T) {
    fun take(n: int, step: int = 1): int = n + step
}
val scale = { n: int -> n * 2 }
fun pick(n: int): int = n
fun pick(n: bool): int = 1
fun a(box: Box<int>, x: int?): int = box.take(x)
fun b(box: Box<int>): int = box.take()
fun c(): Box<int> = Box<int>(1, 2)
fun d(): int {
    val n = 1
    val n = 2
    n
}
fun e(): int {
    val scale = 3
    scale(1)
}
fun f(): int = int(true)
fun g(x: int?): int = x[0]
fun h() { while (1) {} }
fun i(var xs: array<int>) { xs.append("x") }
fun j(): int = pick("x")
fun main: int = 0
ABLA
# Only the use of row inside the bad loop depends on the source. Keep unrelated() and the out-of-scope use.
cat >"$output_directory/loops.ab" <<'ABLA'
import "abla/json"
resource class State(var count: int)
fun read(rows: Json) {
    for (row in rows) {
        row.isNull()
        unrelated()
    }
    val first = rows[0]
    row
}
fun watch(i: Json) {
   val job = thread { i }
    await job
}
fun check() {
    val m = Mutex(State(0))
    val count = m.with { s -> s.count }
    val other = m
    val shared = Shared(State(1))
    val second = shared
    val weak = shared.downgrade()
    val third = weak
}
fun main {}
ABLA
cat >"$output_directory/local-json.ab" <<'ABLA'
class Json
fun read(rows: Json) {
    for (row in rows) row
    val first = rows[0]
}
fun main {}
ABLA
cat >"$output_directory/controls.ab" <<'ABLA'
import "abla/json"
resource class State(var count: int)
resource class Input(val value: int)
fun read(rows: Json) {
    for (i in 0 until rows.size()) rows.at(i).isNull()
    val first = rows.getOrNull(0)
}
fun watch(i: int) {
    val input = Shared(Input(i))
    val job = thread { input.get().value }
    await job
}
fun main {
    read(jsonParse("[1]").value)
    watch(1)
    val m = Mutex(State(0))
    val count = m.with { var s -> s.count }
    val other = m.clone()
    val shared = Shared(State(1))
    val second = shared.clone()
    val weak = shared.downgrade()
    val third = weak.clone()
    val single = State(2)
    val fourth = move(single)
}
ABLA
"$compiler" --emit-llvm "$output_directory/controls.ab" >/dev/null
for fixture in fallback arguments loops local-json; do
    if "$compiler" --diagnostic-format=legacy --emit-llvm "$output_directory/$fixture.ab" > /dev/null 2>"$output_directory/$fixture.log"; then
        echo "semantic-help: $fixture errors compiled" >&2
        exit 1
    else
        [[ $? == 1 ]]
    fi
done
expect loops 'help: a JSON array is a `Json` value. Use `for (i in 0 until rows.size())` and read each element with `rows.at(i)`.'
expect loops 'help: use `rows.getOrNull(0)` to read a JSON array element, or `rows.at(0)` if the index is in bounds.'
expect loops 'help: `Mutex.with` requires a `var` parameter even when the callback only reads the value. Write `{ var s -> … }`.'
for handle in m shared weak; do
    expect loops "help: use \`$handle.clone()\` to share this handle and keep using \`$handle\`. Use \`move($handle)\` only if you no longer need the original."
done
absent loops 'jobs.clone()'
absent local-json 'getOrNull'
absent local-json '.at('
absent local-json 'identifier:row'
if "$compiler" --emit-llvm "$project_root/tests/cases/affine-default/invalid.ab" >/dev/null 2>"$output_directory/ticket.log"; then
    exit 1
fi
expect ticket 'error[E_SEMANTIC]: This operation takes ownership of `ticket`. Pass `move(ticket)` to give it up.'
absent ticket '.clone()'
expect arguments 'help: no overload of `pick` matches this call with argument types `(string)`.'
expect arguments 'help: `Box<int>.take` takes `int` there, and this argument is `int?`'
expect arguments 'help: `Box<int>.take` expects 1 to 2 arguments, but this call gives 0'
expect arguments 'help: the constructor for `Box<int>` expects 1 argument, but this call gives 2'
expect arguments 'help: `n` is already declared in this scope. Choose another name or remove the second declaration.'
expect arguments 'help: the local binding `scale` hides a global value of the same name. Rename the local binding to refer to the global value.'
expect arguments 'help: this conversion cannot turn `bool` into `int`.'
expect arguments 'help: you cannot index `int?` with `[ ]`. Use an array or a string.'
expect arguments 'help: a `while` condition must be `bool`, but this one is `int`.'
expect arguments 'help: this array holds `int` values, but the value passed to `append` is `string`.'
expect fallback 'help: no value called `absentValue` is visible here. Check its spelling or declare it before use.'
expect fallback 'help: no function or class called `absentFunction` is visible here. Check its spelling and imports.'
expect fallback 'help: `Box<int>` has no method `absentMethod` in scope. Check its spelling and any extension imports.'
expect fallback 'help: `==` cannot compare `int?` with `string`.'
expect fallback 'help: `<` cannot order values of type `Box<int>`.'
expect fallback 'help: an `if` condition must be `bool`, but this one is `int`.'
expect fallback 'help: both operands of `&&` must be `bool`, but this operand is `int`.'
expect fallback 'help: both operands of `||` must be `bool`, but this operand is `string`.'

# Arithmetic recovery uses an internal placeholder. The conversion must not present it as a type.
if "$compiler" --emit-llvm "$project_root/tests/cases/integer-literal-operand/invalid-variable.ab" > /dev/null 2>"$output_directory/recovery.log"; then
    exit 1
fi
expect recovery 'help: check the type of the value being converted to `int`.'
absent recovery 'help: this conversion cannot turn `opaque`'

# The generated JSON conversion has a more useful explanation than the overload helper name.
if "$compiler" --emit-llvm "$project_root/tests/cases/modules/json-unconvertible.ab" > /dev/null 2>"$output_directory/json.log"; then
    exit 1
fi
grep -F 'detail: call.overload-no-match:ablaJsonValue' "$output_directory/json.log" >/dev/null
grep -F 'help: $json can' "$output_directory/json.log" >/dev/null
absent json 'help: no overload'

# A generated module names its own problem in a call to nothing: advice on that name's spelling is no help.
cat >"$output_directory/generated.ab" <<'ABLA'
import "abla/compiler"
#compilerGenerateModule("sentinel", "fun problem(): int = GENERATOR_ERROR__too_large()\nfun other(): int = GENERATOR_ERROR__value\n")
fun main: int = 0
ABLA
if "$compiler" --emit-llvm "$output_directory/generated.ab" >/dev/null 2>"$output_directory/generated.log"; then
    echo "semantic-help: a generated problem compiled" >&2
    exit 1
fi
expect generated 'error[E_SEMANTIC]: There is no function called `GENERATOR_ERROR__too_large` here.'
expect generated 'detail: call.target:GENERATOR_ERROR__too_large'
grep -qF 'identifier:GENERATOR_ERROR__value' "$output_directory/generated.log" || { cat "$output_directory/generated.log" >&2; exit 1; }
absent generated 'is visible here. Check its spelling'

# A close spelling can be private in its own module. Examples stay public.
cat >"$output_directory/choices.ab" <<'ABLA'
class Choices(val coat: int, val boat: int) {
    fun measure(): int = 0
}
private fun Choices.hidden(): int = 0
private class SecretBox {
    fun total(): int = 0
}
ABLA
cat >"$output_directory/members.ab" <<'ABLA'
import "abla/net"
import "./choices.ab"
fun other(c: Choices): int = c.measur()
fun inaccessible(c: Choices): int = c.hidde()
fun probe(c: Choices): int = c.hidde
fun tied(c: Choices): int = c.goat
fun status(s: SocketWriteResult): bool = s.ok
fun main: int = 0
ABLA
if "$compiler" --emit-llvm "$output_directory/members.ab" >/dev/null 2>"$output_directory/members.log"; then exit 1; fi
expect members 'help: Members of `Choices` include `coat`, `boat`, `measure()`.'
expect members 'help: Did you mean `measure`?'
expect members 'help: Did you mean `boat` or `coat`?'
absent members 'hidden'
expect members 'error[E_SEMANTIC]: `SocketWriteResult` has no visible field called `ok`.'
expect members 'help: Members of `SocketWriteResult` include `written`, `status`, `errorCode`, `succeeded()`, `timedOut()`.'
expect members 'detail: member:SocketWriteResult.ok'

cp "$output_directory/choices.ab" "$output_directory/local-members.ab"
cat >>"$output_directory/local-members.ab" <<'ABLA'
fun inside(c: Choices): int = c.hidde()
fun localMeasure(c: Choices): int = c.measur()
fun distant(c: Choices): int = c.absentMember
fun own(box: SecretBox): int = box.tota()
fun main: int = 0
ABLA
if "$compiler" --emit-llvm "$output_directory/local-members.ab" >/dev/null 2>"$output_directory/local-members.log"; then exit 1; fi
expect local-members 'help: Did you mean `hidden`?'
expect local-members 'help: Did you mean `measure`?'
expect local-members 'help: Did you mean `total`?'
expect local-members 'help: Members of `Choices` include `coat`, `boat`, `measure()`.'

for scope in ordinary trusted; do
    prefix=""
    if [[ $scope == trusted ]]; then prefix="trusted "; fi
    cat >"$output_directory/$scope.ab" <<ABLA
import "abla/fs/secure"
import "abla/bytes"
${prefix}fun addressOf(m: FileMap): int = m.nativeAddres()
${prefix}fun bufferPart(b: ByteBuffer): string = b.stag
${prefix}fun unknown(b: ByteBuffer): string = b.noSuchField
fun main: int = 0
ABLA
    if "$compiler" --emit-llvm "$output_directory/$scope.ab" >/dev/null 2>"$output_directory/$scope.log"; then exit 1; fi
    expect "$scope" 'error[E_SEMANTIC]: No method called `nativeAddres` is visible on `FileMap`.'
    expect "$scope" 'help: Members of `ByteBuffer` include `sealed`, `byteCount`, `staged`.'
done
expect trusted 'help: Did you mean `stage`?'
absent ordinary '`stage`'
expect trusted 'help: Did you mean `nativeAddress`?'
absent ordinary 'nativeAddress'

build everyday
# The machine-readable lines are as they were.
for line in 'method.unknown:Point.lenght@' 'member:Point.lenght' 'function.argument:area@' 'assignment.type:d@' \
    'call.target:aera' 'identifier:widht@' 'function.arity:area' 'constructor.argument:Point' 'array.element-type' \
    'local.initializer:n' 'function.result:half:i64:string'; do
    grep -qF "error[E_SEMANTIC]: $line" "$output_directory/everyday.log" ||
        { echo "semantic-help: everyday: no error line \"$line\"" >&2; exit 1; }
done
expect everyday 'help: `Point` has no method `lenght`; did you mean `length`?'
expect everyday 'help: `Point` has no field `lenght`; did you mean `length`?'
expect everyday 'help: `area` takes `int` there, and this argument is `string`; use `.parseInt()` on the text and handle `null` for invalid input or overflow'
expect everyday 'help: `d` is declared `int`, and the value is `string`; use `.parseInt()` on the text and handle `null` for invalid input or overflow'
expect everyday 'help: no function or class named `aera` is visible here; did you mean `area`?'
expect everyday 'help: nothing named `widht` is visible here; did you mean `width`?'
expect everyday 'help: `area` expects 2 arguments, but this call gives 1'
expect everyday 'help: parameter `x` of `Point` expects `int`, but got `string`; use `.parseInt()` on the text and handle `null` for invalid input or overflow'
expect everyday 'help: an array literal'"'"'s elements all have the array'"'"'s element type, and one of these doesn'"'"'t'
expect everyday 'help: `n` is declared `string`, and the initializer is `int`; to make text of it, put the expression inside a string template'
expect everyday 'help: `half` is declared to return `int`, and this value is `string`; use `.parseInt()` on the text and handle `null` for invalid input or overflow'
absent everyday 'named `completelyUnrelatedName`'
absent everyday 'called `aera`'
absent everyday 'called `widht`'
absent everyday 'method `lenght` in scope'
cat > "$output_directory/messages.ab" <<'ABLA'
import "abla/json"
import "abla/result"

class Plain(val error: int)
fun adder(n: int): (int) -> int = { x: int -> x + n }
fun scale(value: int, factor: int = 2): int = value * factor
fun check(parsed: JsonParseResult, failure: Err<string>, plain: Plain): void {
    val a = parsed.message
    val b = failure.message
    val c = scale(1, 2, 3)
    val d = adder(2)()
    val e = plain.message
}
fun main: int = 0
ABLA
if "$compiler" --diagnostic-format=legacy build "$output_directory/messages.ab" -o "$output_directory/messages" --fast > "$output_directory/messages.log" 2>&1; then
    echo "semantic-help: invalid member and arity calls built" >&2
    exit 1
fi
expect messages 'help: read `error.message` on `JsonParseResult` to get the message'
expect messages 'help: read `error.message` on `Err<string>` to get the message'
expect messages 'help: `scale` expects 1 to 2 arguments, but this call gives 3'
expect messages 'help: the function value expects 1 argument, but this call gives 0'
expect messages 'error[E_SEMANTIC]: member:Plain.message'
absent messages 'read `error.message` on `Plain`'

build hidden
expect hidden 'help: no function or class named `helperTwp` is visible here; did you mean `helperTwo`?'
absent hidden 'did you mean `helperOne`'

# The importing alias changes the compiler's spelling, not what the author
# of the imported module can write. Keep generated and foreign names hidden.
mkdir -p "$output_directory/alias"
cat >"$output_directory/alias/main.ab" <<'ABLA'
import "./user.ab" as user
fun main: int = user.example()
ABLA
echo 'fun remoteOnly(): int = 0' >"$output_directory/alias/other.ab"
cat >"$output_directory/alias/user.ab" <<'ABLA'
import "./other.ab" as other
fun parseInts(text: string): int = 42
private fun privateOnly(): int = 0
fun manyKinds(x: int): int = x
fun manyKinds(x: string): int = 1
fun internalOnly__impl(): int = 1
fun example(): int {
    val a = remoteOnli()
    val b = privateOnli()
    val c = manyKindz(1)
    val d = internalOnli()
    parseInt("42")
}
ABLA
if "$compiler" --diagnostic-format=legacy --emit-llvm "$output_directory/alias/main.ab" > /dev/null 2>"$output_directory/alias.log"; then
    echo "semantic-help: invalid calls in aliased module compiled" >&2
    exit 1
fi
expect alias 'help: no function or class named `parseInt` is visible here; did you mean `parseInts`?'
for name in remoteOnli privateOnli manyKindz internalOnli; do
    expect alias "error[E_SEMANTIC]: call.target:$name"
    absent alias "named \`$name\` is visible here"
done
absent alias 'text.parseInt()'

# Messages that name the source's own types, and the way out: a `val` assigned again (a local, a parameter, a loop's variable, a field)
# says what it is and points at its declaration; a value that may be null in a sum, once; text plus a number; a template of a nullable.
build immutable
expect immutable 'help: `count` is a `val`, which is set once; declare it `var count` to be able to assign it'
expect immutable 'help: `step` is a parameter, and a parameter can'"'"'t be assigned; copy it into a local that changes: `var stepNow = step`'
expect immutable 'help: `i` is the loop'"'"'s variable, set by the loop for each element; to keep a value that changes, declare a `var` before the loop'
expect immutable 'help: `total` is a `val` field of `Counter`, set when the object is made; declare it `var total` in the class to assign it, or make a new `Counter`'
expect immutable 'note: `count` is declared here with `val`'
expect immutable 'note: `step` is a parameter, declared here'
expect immutable 'note: `Counter` is declared here'
for line in 'assignment.immutable:count' 'assignment.immutable:step' 'assignment.immutable:i' 'member.immutable:Counter.total'; do
    grep -qxF "error[E_SEMANTIC]: $line" "$output_directory/immutable.log" || { echo "semantic-help: immutable: no error line \"$line\"" >&2; exit 1; }
done
build nullable
[[ $(grep -c '^error\[' "$output_directory/nullable.log") -eq 2 ]] ||
    { echo "semantic-help: nullable: not two errors (the sum with a nullable, and the text plus a number)" >&2; cat "$output_directory/nullable.log" >&2; exit 1; }
expect nullable 'help: `width` is `int?`, which can be null, so `+` can'"'"'t use it yet: check `if (width != null)` first, or give it a default: `(width ?? 0)`'
expect nullable 'help: `+` joins two strings. Use `"${1}"` for the right operand.'
absent nullable 'string.interpolation'
build nullable-print
expect nullable-print 'error[E_SEMANTIC]: string.interpolation:nullable:i64'
expect nullable-print 'help: `${...}` puts a value into text, and this one is `int?`, which can be null: give it a default with `??` or check it first'
build class-print
expect class-print 'error[E_SEMANTIC]: string.interpolation:Point'
expect class-print 'help: a class has no text in a template unless it implements `Text` (`import "abla/text/render"`, then `class Point(...) : Text` with a `fun text(): string`): or interpolate one of its fields'
build arith-function
expect arith-function 'help: `+` takes two numbers of one type, and these are `(int) -> int` and `int`'
absent arith-function 'these are `function:'
build shown-types
expect shown-types 'help: `total` takes `array<int>` there, and this argument is `Map<string, int>`'
expect shown-types 'help: `twice` takes `int` there, and this argument is `int?`'
expect shown-types 'help: `twice` takes `int` there, and this argument is `Box<int>`'
absent shown-types 'this argument is `nullable`'
absent shown-types 'help: `total` takes `array:'

# Five uses of println without abla/io: five errors, and on the command line one help line; an assignment of a string
# to an int names both types (from the nodes: its code names only the target).
build repeated
absent repeated 'called `println`'
[[ $(grep -c '^error\[E_SEMANTIC\]: call.target:println$' "$output_directory/repeated.log") -eq 5 ]] ||
    { echo "semantic-help: repeated: not five errors" >&2; cat "$output_directory/repeated.log" >&2; exit 1; }
[[ $(grep -c '^help: `println` is declared in abla/io' "$output_directory/repeated.log") -eq 1 ]] ||
    { echo "semantic-help: repeated: the command line repeats the help line" >&2; cat "$output_directory/repeated.log" >&2; exit 1; }
expect repeated 'help: `count` is declared `int`, and the value is `string`; use `.parseInt()` on the text and handle `null` for invalid input or overflow'
# The editor's analysis keeps the help on each of the five (a `help` field per diagnostic).
node -e '
const lines = [
  { schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [process.argv[1]], clientName: "semantic-help", clientVersion: "1", analysisMode: "graph-v1" } },
  { schema: 1, id: 2, method: "analyze", params: { roots: [process.argv[2]] } },
  { schema: 1, id: 3, method: "shutdown", params: {} },
];
require("fs").writeFileSync(process.argv[3], lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$project_root/tests/cases/semantic-help" "$project_root/tests/cases/semantic-help/repeated.ab" "$output_directory/analyze.jsonl"
"$compiler" analyze --stdio < "$output_directory/analyze.jsonl" > "$output_directory/analyze.out" 2> "$output_directory/analyze.err"
node -e '
const lines = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const all = [];
for (const line of lines) for (const document of (line.result && line.result.documents) || []) all.push(...(document.diagnostics || []));
const println = all.filter((d) => d.message === "error[E_SEMANTIC]: call.target:println");
const helped = println.filter((d) => Array.isArray(d.help) && d.help.some((h) => h.startsWith("`println` is declared in abla/io")));
const count = all.find((d) => d.message.startsWith("error[E_SEMANTIC]: assignment.type:count@"));
if (println.length !== 5 || helped.length !== 5) { console.error(`analysis: ${println.length} println errors, ${helped.length} with the help`); process.exit(1); }
if (!count || !(count.help || []).some((h) => h.startsWith("`count` is declared `int`, and the value is `string`"))) { console.error("analysis: the assignment has no typed help"); process.exit(1); }
' "$output_directory/analyze.out" || { echo "semantic-help: the editor's analysis lost a help line" >&2; exit 1; }
# The editor's analysis also gives each of those errors the edit that fixes it, as data (a "fixes" field next to "help"):
# a did-you-mean renames the name in its own range, a missing import adds the import line after the last import (or the
# header comments). Applied to the source, the edits give the corrected names and the one import line.
node -e '
const fs = require("fs");
const [root, dir, out, fallback, args, loops] = process.argv.slice(1);
const files = [dir + "/everyday.ab", dir + "/repeated.ab", fallback, args, loops];
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [root], clientName: "semantic-help", clientVersion: "1", analysisMode: "graph-v1" } }];
files.forEach((file, i) => lines.push({ schema: 1, id: 2 + i, method: "analyze", params: { roots: [file] } }));
lines.push({ schema: 1, id: 9, method: "shutdown", params: {} });
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$project_root/tests/cases/semantic-help" "$project_root/tests/cases/semantic-help" "$output_directory/fixes.jsonl" "$output_directory/fallback.ab" "$output_directory/arguments.ab" "$output_directory/loops.ab"
"$compiler" analyze --stdio < "$output_directory/fixes.jsonl" > "$output_directory/fixes.out" 2> "$output_directory/fixes.err"
node -e '
const fs = require("fs");
const dir = process.argv[2];
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const fail = (message) => { console.error("fixes: " + message); process.exit(1); };
const documentOf = (id, file) => {
  const answer = answers.find((a) => a.id === id);
  const document = ((answer && answer.result && answer.result.documents) || []).find((d) => d.uri.endsWith("/" + file));
  if (!document) fail("no document " + file);
  return document;
};
const apply = (text, edits) => {
  const bytes = Buffer.from(text);
  let out = Buffer.alloc(0), at = 0;
  for (const e of edits.slice().sort((a, b) => a.range.start - b.range.start)) {
    out = Buffer.concat([out, bytes.subarray(at, e.range.start), Buffer.from(e.newText)]);
    at = e.range.end;
  }
  return Buffer.concat([out, bytes.subarray(at)]).toString();
};
const checkHints = (id, file, log, expected) => {
  const fallback = documentOf(id, file).diagnostics.filter(d => d.code === "E_SEMANTIC");
  const cli = fs.readFileSync(log, "utf8").split("\n");
  const headers = cli.filter(l => l.startsWith("error["));
  const hints = cli.filter(l => l.startsWith("help: ")).map(l => l.slice(6));
  const sources = cli.filter(l => l.startsWith("source[semantic]:"));
  if ([headers, hints, sources, fallback].some(a => a.length !== expected.length)) fail("expected " + expected.length + " errors, each with one hint");
  for (let i = 0; i < fallback.length; i++) {
    const d = fallback[i];
    const [message, start, end, replacement, editorEnd = end] = expected[i];
    if (headers[i] !== "error[E_SEMANTIC]: " + message || !sources[i].endsWith(":" + start + ":" + end) ||
        d.range.start !== start || d.range.end !== editorEnd) fail("changed header or location for " + message);
    if (d.message !== headers[i] || d.help?.length !== 1 || d.help[0] !== hints[i])
      fail("CLI and analysis disagree on fallback " + i + ": " + JSON.stringify(d));
    if (replacement) {
      const edit = d.fixes?.[0]?.edits?.[0];
      if (edit?.newText !== replacement || edit.range.start !== start || edit.range.end !== end)
        fail("missing correction for " + message);
    } else if (d.fixes?.length) fail("unexpected correction for " + message);
  }
};
// Both views start at the same byte. For an unknown call or method the CLI keeps its
// point and the editor covers the entire written name (optional fifth field).
checkHints(4, "fallback.ab", process.argv[3], [
  ["identifier:absentValue@53", 53, 64], ["call.target:absentFunction", 90, 91, null, 104],
  ["method.unknown:Box<i64>.absentMethod@151", 151, 152, null, 163],
  ["comparison.type:nullable:i64:string", 200, 201], ["comparison.type:Box<i64>:Box<i64>", 255, 256],
  ["if.condition", 287, 288], ["logical.type", 325, 326], ["logical.type", 372, 373],
]);
checkHints(5, "arguments.ab", process.argv[4], [
  ["call.overload-no-match:pick(string)", 526, 535],
  ["method.argument:Box<i64>.take@213:i64:nullable:i64", 213, 214],
  ["method.arity:Box<i64>.take@244", 244, 245], ["constructor.arity:Box<i64>", 287, 288],
  ["local.duplicate:n", 323, 324], ["call.not-function:scale@378", 378, 379],
  ["type.constructor-argument:int", 408, 409], ["index.receiver:nullable:i64", 438, 439],
  ["while.condition", 458, 459], ["append.value", 504, 505],
]);
checkHints(6, "loops.ab", process.argv[5], [
  ["for.source", 95, 96], ["call.target:unrelated", 132, 133, null, 141], ["index.receiver:Json", 171, 172],
  ["identifier:row@178", 178, 181, "rows"], ["thread.capture-type:i:Json", 218, 219],
  ["mutex.with.callback-mode", 319, 320], ["ownership.move-required:local.other:m", 345, 346],
  ["ownership.move-required:local.second:shared", 398, 399], ["ownership.move-required:local.third:weak", 455, 456],
]);
const everyday = documentOf(2, "everyday.ab");
const source = fs.readFileSync(dir + "/everyday.ab", "utf8");
const bytes = Buffer.from(source);
const renames = [];
for (const d of everyday.diagnostics) for (const fix of d.fixes || []) {
  if (fix.kind !== "replace" || fix.edits.length !== 1) fail("a rename is not one replace edit: " + JSON.stringify(fix));
  const e = fix.edits[0];
  renames.push(bytes.subarray(e.range.start, e.range.end).toString() + ">" + e.newText + " " + fix.title);
}
const q = String.fromCharCode(96);
for (const name of [["lenght", "length"], ["aera", "area"], ["widht", "width"]]) {
  const want = name[0] + ">" + name[1] + " Change to " + q + name[1] + q;
  if (!renames.includes(want)) fail("no fix \"" + want + "\" in " + JSON.stringify(renames));
}
if (everyday.diagnostics.some((d) => (d.fixes || []).length && !(d.help || []).length)) fail("a fix without help");
if (everyday.diagnostics.some((d) => d.message.includes("completelyUnrelatedName") && d.fixes)) fail("a far name has a fix");
const repeated = documentOf(3, "repeated.ab");
const text = fs.readFileSync(dir + "/repeated.ab", "utf8");
const imports = repeated.diagnostics.flatMap((d) => d.fixes || []).filter((f) => f.kind === "import");
if (imports.length !== 5) fail(imports.length + " import fixes on the five println errors");
for (const fix of imports) {
  if (fix.title !== "Add import \"abla/io\"" || fix.edits.length !== 1) fail("import fix " + JSON.stringify(fix));
  const fixed = apply(text, fix.edits);
  const header = text.slice(0, text.indexOf("fun main"));
  if (fixed !== header + "import \"abla/io\"\n" + text.slice(header.length)) fail("the import is not after the header comments:\n" + fixed);
}
' "$output_directory/fixes.out" "$project_root/tests/cases/semantic-help" "$output_directory/fallback.log" "$output_directory/arguments.log" "$output_directory/loops.log" || { echo "semantic-help: the editor's analysis lost a fix" >&2; exit 1; }
echo "semantic-help: CLI and editor agree on fallback hints and their locations. Specific hints and fixes take priority. Repeated hints print once and stay on each editor diagnostic."
