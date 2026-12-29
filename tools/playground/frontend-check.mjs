// Checks the front end built for wasm32 (src/browser_main.ab), under Node with the page's host:
//   node frontend-check.mjs <browser-frontend.wasm> <repository root> [CLI WASI fixtures directory]
// It lowers a hello and a program with a compile-time site, reports a wrong program's error, and runs programs with the compiler's
// evaluator (output, exit status, a runtime error, standard input).
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";
import { boundedCompiler, compile, compileGuest, createBase, run } from "./host.mjs";
import { runGuest } from "./guest.mjs";
import { runGuestWithDeadline } from "./guest-host.mjs";
import { nodeGuestWorker } from "./node-guest-worker.mjs";

const coldHello = process.argv[2] === "--cold-hello";
const [wasmPath, root, wasiDirectory] = process.argv.slice(coldHello ? 3 : 2);
const module = await WebAssembly.compile(readFileSync(wasmPath));
const stdlib = new Map();
const walk = (directory) => {
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
        const path = join(directory, entry.name);
        if (entry.isDirectory()) walk(path);
        else if (entry.name.endsWith(".ab") || entry.name.endsWith(".toml")) stdlib.set(relative(join(root, "stdlib"), path), readFileSync(path));
    }
};
walk(join(root, "stdlib"));
const base = createBase(stdlib);

let failed = 0;
const check = (name, ok, detail = "") => {
    if (!ok) failed++;
    console.log(`${ok ? "ok  " : "FAIL"} ${name}${detail ? ": " + detail : ""}`);
};

const hello = 'import "abla/io"\n\nfun main: int {\n    println("hello")\n    0\n}\n';
const staged = 'import "abla/io"\n\nfun inc(n: int): int = n + 1\n\nval v = #inc(1)\n\nfun main: int {\n    println("$v")\n    0\n}\n';
for (const [name, source] of (coldHello ? [["hello", hello]] : [["hello", hello], ["compile-time site", staged]])) {
    const result = await compile(module, base, new Map([["main.ab", source]]));
    const lowered = /lowered: (\d+) functions/.exec(result.stderr);
    const ok = result.status === 0 && lowered !== null;
    check(`lower ${name}`, ok, ok ? `${lowered[1]} functions` : result.stderr.slice(-400) || `compiler exit ${result.status} without a lowering report`);
}
if (coldHello) process.exit(failed ? 1 : 0);
for (const name of ["parameter.ab", "default.ab"]) {
    const source = readFileSync(join(root, "tests/cases/diagnostic-related", name), "utf8");
    const files = new Map([["main.ab", source]]);
    const checked = await compile(module, base, files);
    const result = await run(module, base, files);
    const begin = source.indexOf("input:");
    check(name + " note spans its name", checked.stderr.includes(":" + begin + ":" + (begin + 5)) &&
        result.diagnostics.includes("main.ab:3:5") && result.locations[0]?.line === 4,
        result.diagnostics.includes("main.ab:3:5") ? "" : result.diagnostics);
}
// A warning survives a successful Check and belongs to the user's file.
{
    const source = 'import "abla/result"\nfun main: int {\n    failed<int>("save", "full")\n    task { 1 }\n    val a = [1]\n    for (x in a) a.clear()\n    a.sortedBy { x, y -> x < y }\n    val later = task { 2 }\n    0\n}\n';
    const files = new Map([["main.ab", source]]);
    const checked = await compile(module, base, files);
    const evaluated = await run(module, base, files);
    const warning = evaluated.locations.find(l => l.code === "W_DISCARDED_RESULT");
    check("discarded sorted copy in Check and Run", checked.stderr.includes("warning[W_DISCARDED_ARRAY_COPY]") &&
        evaluated.locations.some(l => l.code === "W_DISCARDED_ARRAY_COPY" && l.line === 7), checked.stderr.slice(-400));
    check("shrinking array in Check and Run", checked.stderr.includes("warning[W_LOOP_SHRINKS_ARRAY]") &&
        evaluated.locations.some(l => l.code === "W_LOOP_SHRINKS_ARRAY" && l.line === 6), checked.stderr.slice(-400));
    check("discarded Task is a warning in Check", checked.stderr.includes("warning[W_DISCARDED_TASK]") &&
        evaluated.locations.some(l => l.code === "W_DISCARDED_TASK" && l.line === 4) &&
        evaluated.locations.some(l => l.code === "W_DISCARDED_TASK" && l.line === 8) &&
        checked.stderr.includes("await later"), checked.stderr.slice(-400));
    check("discarded Result is a warning in Check", checked.status === 0 &&
        checked.stderr.includes("warning[W_DISCARDED_RESULT]") && evaluated.ok &&
        warning?.severity === "warning" && warning.file === "main.ab" && warning.line === 3 &&
        warning.column === 5 && evaluated.diagnostics.includes("Handle the result"), warning ? "" : checked.stderr.slice(-400));
}
// Check a dropped save without running any filesystem operation.
{
    const source = 'import "abla/fs"\nfun save(): void { Path("notes").writeTextAtomic("hello") }\nfun main: int = 0\n';
    const checked = await compile(module, base, new Map([["main.ab", source]]));
    check("discarded file save in Check", checked.status === 0 &&
        checked.stderr.includes("warning[W_DISCARDED_FILE_WRITE]") &&
        checked.stderr.includes("if (!path.writeTextAtomic(text))"), checked.stderr.slice(-400));
}
// Check and Run must catch invalid bodies before evaluating main, including
// a function that main never calls. A runtime trap is not an ownership error.
{
    const item = "resource class Item(val n: int)\n";
    const moved = "val item = Item(42)\n    val other = move(item)\n    item.n";
    const bad = item + `fun main: int {\n    ${moved}\n}\n`;
    const cases = [
        ["local", bad, "use-after-move"],
        ["field", item + `resource class Holder(val child: Item)
fun main: int {
    val box = Holder(Item(42))
    val another = move(box.child)
    box.child.n
}
`, "use-after-move"],
        ["conditional", item + `fun consume(own item: Item) { }
fun check(flag: bool): int {
    val item = Item(42)
    if (flag) consume(move(item))
    item.n
}
fun main: int = check(true)
`, "use-after-conditional-move"],
        ["once", "fun twice(own cb: FnOnce() -> int): int = cb() + cb()\nfun main: int = twice(move { -> 21 })\n", "once-called-again"],
        ["await", "fun main: int {\n    val work = task { 21 }\n    val first = await work\n    first + await work\n}\n", "use-after-move"],
        ["unused", item + `fun unused(): int {\n    ${moved}\n}\nfun main: int = 0\n`, "use-after-move"],
        ["method", item + `class C {\n    fun check(): int {\n    ${moved}\n    }\n}\nfun main: int = C().check()\n`, "use-after-move"],
    ];
    for (const [name, source, kind] of cases) {
        const files = new Map([["main.ab", source]]);
        const checked = await compile(module, base, files);
        const ran = await run(module, base, files);
        const error = "error[E_OWNERSHIP]: ownership." + kind;
        const ok = checked.status === 1 && checked.stderr.includes(error) && checked.stderr.includes("errors=1 ") &&
            !ran.ok && ran.diagnostics.includes("detail: ownership." + kind + ":") &&
            ran.locations.length === 1 && ran.locations[0].file === "main.ab" && ran.locations[0].code === "E_OWNERSHIP" &&
            ran.locations[0].message.startsWith("In `") &&
            ran.diagnostics.includes("error[E_OWNERSHIP]: " + ran.locations[0].message) &&
            ran.diagnostics.match(/^error\[E_OWNERSHIP\]/gm)?.length === 1;
        check(`ownership before evaluation (${name})`, ok, ok ? "" : checked.stderr + ran.diagnostics);
    }
    // The host marks only the generated wrapper. The same path can be user code.
    const files = new Map([["eval.ab", bad]]);
    const user = await compile(module, base, files, { entry: "eval.ab" });
    const wrapper = await compile(module, base, files, { entry: "eval.ab", evaluation: true });
    check("ownership excludes only the marked wrapper", user.stderr.includes("error[E_OWNERSHIP]") && wrapper.status === 0);
    const valid = await run(module, base, new Map([["main.ab", bad.replace("item.n", "other.n")]]));
    check("ownership allows the new owner", valid.ok && valid.status === 42);
}
// The instance tag belongs in the context, never in the file path. Both
// the template and its specialization point at the same written method name.
{
    const source = 'fun <T> readBox(v: T): int = v.oops()\nfun main: int = readBox<int>(2)\n';
    const files = new Map([["main.ab", source]]);
    const direct = await compile(module, base, files);
    const result = await run(module, base, files);
    const context = "context[generic-instance]: readBox<i64>";
    const ok = direct.stderr.includes("errors=1 parser=0 extension=0 semantic=1 ir=0") &&
        !direct.stderr.includes(context) && !direct.stderr.includes("\u001f") &&
        !result.diagnostics.includes(context) && result.locations.length === 1 &&
        result.locations.every(l => l.file === "main.ab" && l.line === 1 && l.column === 32) &&
        result.diagnostics.includes("method.unknown:T.oops") && !result.diagnostics.includes("method.unknown:i64.oops");
    check("generic body errors keep their source locations", ok, ok ? "" : direct.stderr + result.diagnostics);
}
{
    const source = 'class Bag<T> {}\nfun main: int = Bag<Bag<string>>().oops()\n';
    const files = new Map([["main.ab", source]]);
    const direct = await compile(module, base, files);
    const result = await run(module, base, files);
    const message = "method.unknown:Bag<Bag<string>>.oops";
    const ok = direct.stderr.includes(message) && result.locations.length === 1 &&
        result.locations[0].message === "No method called `oops` is visible on `Bag<Bag<string>>`." && result.locations[0].line === 2 &&
        result.diagnostics.includes(message) && !result.diagnostics.includes("__abla_");
    check("nested generic names in direct and aliased diagnostics", ok, ok ? "" : direct.stderr + result.diagnostics);
}
// Only P lacks readX. Keep the receiver and argument errors on the other calls.
{
    const source = name => readFileSync(join(root, "tests/cases/semantic-help", name), "utf8");
    const files = new Map([["main.ab", source("overload-member.ab")], ["overload-lib.ab", source("overload-lib.ab")]]);
    const result = await run(module, base, files);
    const errors = result.locations.map(l => l.message);
    const ok = result.diagnostics.includes("detail: call.overload-ambiguous:A.pick") &&
        errors.length === 9 && errors.filter(e => e.startsWith("No overload of `")).length === 5 &&
        ["The compiler cannot choose between these overloads.", "No value called `noSuchReceiver`", "No value called `noSuchArg`", "No method called `readX` is visible on `P`"]
            .every(prefix => errors.some(e => e.startsWith(prefix)));
    check("failed overloads do not also report missing methods", ok, ok ? "" : result.diagnostics);
}
// The compiler's library lives at /stdlib even when the program lives in /work.
{
    const files = new Map([["main.ab", 'fun main: int = "42".parseDigits() ?? 0\n']]);
    const hint = 'add `import "abla/integer"`';
    const direct = await compile(module, base, files);
    const evaluated = await run(module, base, files);
    check("missing import in direct and evaluator diagnostics",
        direct.status !== 0 && direct.stderr.includes(hint) && !evaluated.ok && evaluated.diagnostics.includes(hint),
        direct.stderr.includes(hint) && evaluated.diagnostics.includes(hint) ? "" : direct.stderr + evaluated.diagnostics);
}
// The evaluator's alias must not hide a better suggestion from this file.
{
    const files = new Map([["main.ab", 'fun parseInts(text: string): int = 42\nfun main: int = parseInt("42")\n']]);
    const hint = 'did you mean `parseInts`?';
    const direct = await compile(module, base, files);
    const evaluated = await run(module, base, files);
    check("same-file suggestion survives the evaluator alias",
        direct.stderr.includes(hint) && evaluated.diagnostics.includes("help: Did you mean `parseInts`?") &&
        !evaluated.diagnostics.includes("text.parseInt()") && !evaluated.diagnostics.includes("; did you mean"),
        evaluated.diagnostics);
}
// The evaluator imports the program under an alias. Its longer internal names
// must not move the tour's errors down the page or past the end of the file.
{
    const source = readFileSync(join(root, "tests/cases/tour/03-arguments.ab"), "utf8");
    const result = await run(module, base, new Map([["main.ab", source]]));
    const places = result.locations.map(l => [l.code, l.file, l.line, l.column]);
    const expected = [
        ["E_NAMED_ARGUMENT_UNKNOWN", "main.ab", 9, 14],
        ["E_NAMED_ARGUMENT_DUPLICATE", "main.ab", 10, 14],
        ["E_NAMED_ARGUMENT_ORDER", "main.ab", 11, 21],
        ["E_NAMED_ARGUMENT_REQUIRED", "main.ab", 12, 5],
        ["E_NAMED_ARGUMENT_TARGET", "main.ab", 13, 5],
    ];
    check("named argument errors point into the written calls", !result.ok && JSON.stringify(places) === JSON.stringify(expected), JSON.stringify(places));
}
{
    const source = readFileSync(join(root, "tests/cases/modules/invalid-finalizer-function-handle.ab"), "utf8");
    const result = await run(module, base, new Map([["main.ab", source]]));
    const [error] = result.locations;
    check("one finalizer error shows both the failure and the request", !result.ok && result.locations.length === 1 &&
        error.code === "E_EXT_FUNCTION_HANDLE_OUT_OF_RANGE" && error.line === 8 && error.column === 5 &&
        result.diagnostics.includes("  --> main.ab:8:5\n") && result.diagnostics.includes("  --> main.ab:35:28"),
        result.diagnostics);
}
const wrong = await compile(module, base, new Map([["main.ab", 'fun main: int = "wrong"\n']]));
check("a wrong return type is an error", wrong.status === 1 && /E_SEMANTIC|error\[/.test(wrong.stderr), wrong.stderr.split("\n").find((line) => line.startsWith("error")) ?? "");

// The parser stops at 128 levels of nesting in the browser (a nested block counts two): the module has a 4 MiB wasm stack, the release build's depth then ends at the engine's own stack near 450 and the development build traps near 180 nested parentheses (a 1 MiB stack trapped at about 160 blocks). A program that nests 50 blocks compiles, and one that nests 100 blocks or 300 parentheses is one E_PARSE_NESTING error, not a trap or a RangeError.
const nestedBlocks = (n) => { let s = "fun nested(x: int): int {\n"; for (let l = 0; l < n; l++) s += `val a${l} = x + ${l}\nif (a${l} > ${l}) {\n`; s += "x\n"; for (let l = n - 1; l >= 0; l--) s += `} else a${l}\n`; return s + "}\nfun main: int = nested(1)\n"; };
const shallow = await compile(module, base, new Map([["main.ab", nestedBlocks(50)]]));
check("50 nested blocks compile", shallow.status === 0, shallow.stderr.slice(0, 150));
// A chain of binary operators is a tree as deep as the chain (src/parser.ab): the development build trapped at 800 `+` (700 in a `#`
// function), and src/browser_main.ab allows 450 in one expression. 450 compile; 451 and 2000 are one E_PARSE_NESTING error.
const concatenation = (n) => `fun main: int {\n    val y = "a"${' + "b"'.repeat(n)}\n    return if (y.size > 0) 0 else 1\n}\n`;
const longest = await compile(module, base, new Map([["main.ab", concatenation(450)]]));
check("450 operators in one expression compile", longest.status === 0, longest.stderr.slice(0, 150));
for (const [name, source] of [["100 nested blocks", nestedBlocks(100)], ["300 nested parentheses", `fun main: int = ${"(".repeat(300)}1${")".repeat(300)}\n`], ["451 operators in one expression", concatenation(451)], ["2000 operators in one expression", concatenation(2000)]]) {
    let outcome;
    try {
        const deep = await compile(module, base, new Map([["main.ab", source]]));
        const errors = deep.stderr.split("\n").filter((line) => line.startsWith("error[")).length;
        outcome = deep.status === 1 && errors === 1 && /E_PARSE_NESTING/.test(deep.stderr) ? "" : `status ${deep.status}, ${errors} errors: ${deep.stderr.slice(0, 120)}`;
    } catch (error) { outcome = `the module trapped: ${error.message}`; }
    check(`${name} are one E_PARSE_NESTING error`, outcome === "", outcome);
}

// A program whose project is the file system root: compile-time code reads its own file there (a prefix test written "$root/" would be "//").
for (const [root, cwd] of [["/work", "/work"], ["/", "/"], ["/work", "/"]]) {
    const reader = 'import "abla/io"\nimport "abla/fs"\nimport "abla/compiler"\n\n#compilerGrant("filesystem.read")\n\nval text = #path("data.txt").readText()\n\nfun main: int {\n    println(text)\n    0\n}\n';
    const project = new Map([["main.ab", reader], ["data.txt", "from the project\n"], ["abla.toml", 'compileCapabilities = ["filesystem.read"]\n']]);
    const result = await compile(module, base, project, { root, cwd });
    check(`a compile-time read, project at ${root}, working directory ${cwd}`, result.status === 0 && result.stdout === "" && /errors=0 /.test(result.stderr), result.stderr.split("\n").find((line) => line.startsWith("error")) ?? "");
}

const fib = 'import "abla/io"\n\nfun fib(n: int): int = if (n < 2) n else fib(n - 1) + fib(n - 2)\n\nfun main: int {\n    println("fib = ${fib(20)}")\n    3\n}\n';
const ran = await run(module, base, new Map([["main.ab", fib]]));
check("run: output and exit status", ran.ok && ran.stdout === "fib = 6765\n" && ran.status === 3, JSON.stringify({ status: ran.status, stdout: ran.stdout }));
const scalar = await run(module, base, new Map([["main.ab",
    'import "abla/io"\nfun main { print(7); println(true) }\n',
]]));
check("run: print scalar values", scalar.ok && scalar.stdout === "7true\n", JSON.stringify(scalar.diagnostics));
const characters = await run(module, base, new Map([["main.ab",
    'import "abla/io"\n\nfun main: int {\n    val text = "a=\'\\"\'"\n    println("${text[0] == \'a\'} ${text[2] == \'\\\'\'} ${\'"\'} ${\'}\'}")\n    \'\\n\'\n}\n',
]]));
check("run: character literals are integer constants, also inside an interpolation",
    characters.ok && characters.stdout === "true true 34 125\n" && characters.status === 10,
    JSON.stringify({ status: characters.status, stdout: characters.stdout, diagnostics: characters.diagnostics }));
const nonAscii = await compile(module, base, new Map([["main.ab", "fun main: int = if (3 == '\u00e9') 1 else 0\n"]]));
check("a non-ASCII character literal is refused with the string to write",
    nonAscii.status === 1 && /E_PARSE_CHAR_NON_ASCII/.test(nonAscii.stderr) && nonAscii.stderr.includes('use a string for non-ASCII text: "\u00e9"'),
    nonAscii.stderr.split("\n")[0]);
const enums = await run(module, base, new Map([["main.ab",
    'import "abla/io"\n\nenum Button { Sm, Md = 5, Ghost }\n\nfun Button.label(): string = when (this) {\n    Button.Sm -> "small"\n    Button.Md -> "medium"\n    Button.Ghost -> "ghost"\n}\n\nfun main: int {\n    val b = Button.fromValue(6)\n    println("${Button.Md} ${Button.Md.value} ${Button.Ghost.label()} ${b == Button.Ghost}")\n    Button.Md.value\n}\n',
]]));
check("run: an enum prints its name, has a number, and a when over it needs no else",
    enums.ok && enums.stdout === "Md 5 ghost true\n" && enums.status === 5,
    JSON.stringify({ status: enums.status, stdout: enums.stdout, diagnostics: enums.diagnostics }));
const missingCase = await compile(module, base, new Map([["main.ab", "enum Button { Sm, Md }\n\nfun main: int = when (Button.Sm) {\n    Button.Sm -> 1\n}\n"]]));
check("a when that leaves out an enum case is refused and names it",
    missingCase.status === 1 && /when\.non-exhaustive:Button/.test(missingCase.stderr) && missingCase.stderr.includes("no arm for Md"),
    missingCase.stderr.split("\n")[0]);
const indexedLoop = await run(module, base, new Map([["main.ab",
    'import "abla/io"\n\nfun main: int {\n    var t = 0\n    for (i, x in [5, 6, 7]) {\n        if (i == 1) continue\n        t = t + i * x\n    }\n    println("$t")\n    t\n}\n',
]]));
check("run: for (i, x in xs) binds the position, which continue still counts",
    indexedLoop.ok && indexedLoop.stdout === "14\n" && indexedLoop.status === 14,
    JSON.stringify({ status: indexedLoop.status, stdout: indexedLoop.stdout, diagnostics: indexedLoop.diagnostics }));
const countedLoops = await run(module, base, new Map([["main.ab",
    'import "abla/io"\n\nfun main: int {\n    var t = ""\n    for (i in 3 downTo 1) t = t + "$i"\n    for (i, x in 0 until 9 step 4) t = t + " $i:$x"\n    println(t)\n    t.size\n}\n',
]]));
check("run: downTo and step count down and in steps, read once",
    countedLoops.ok && countedLoops.stdout === "321 0:0 1:4 2:8\n" && countedLoops.status === 15,
    JSON.stringify({ status: countedLoops.status, stdout: countedLoops.stdout, diagnostics: countedLoops.diagnostics }));
const logged = await run(module, base, new Map([["main.ab",
    'import "abla/io"\nfun main: int { eprintln("exit=12"); eprintln("errors=0 from application"); eprintln("lowered: application message"); eprint("tail"); 7 }\n',
]]));
check("run: program stderr stays separate from the exit status",
    logged.ok && logged.status === 7 && logged.diagnostics === "exit=12\nerrors=0 from application\nlowered: application message\ntail",
    JSON.stringify({ status: logged.status, diagnostics: logged.diagnostics }));
const bad = await run(module, base, new Map([["main.ab", 'import "abla/io"\n\nfun main: int {\n    eprintln("exit=12")\n    val items: array<int> = [1, 2]\n    println("${items[5]}")\n    0\n}\n']]));
check("run: a runtime error names itself and retains program stderr",
    !bad.ok && bad.status === 1 && bad.diagnostics.startsWith("exit=12\n") &&
    /out of bounds/.test(bad.diagnostics) && !bad.diagnostics.includes("abla-playground-exit="),
    bad.diagnostics);
const echo = 'import "abla/io"\n\nfun main {\n    val line = readLine()\n    println("got ${line}")\n}\n';
const input = await run(module, base, new Map([["main.ab", echo]]), { stdin: "ping\n" });
check("run: standard input", input.ok && input.stdout === "got ping\n", JSON.stringify({ stdout: input.stdout, diagnostics: input.diagnostics.slice(0, 160) }));
const whole = readFileSync(join(root, "tests/cases/io/stdin.ab"), "utf8");
const bytes = "🍵\r\n\0x";
const read = await run(module, base, new Map([["main.ab", whole]]), { stdin: "abcd" + bytes });
check("run: bounded standard input", read.ok && read.stdout === "stdin.limit:-1stdin.tooLarge:3ok:8:" + bytes + "ok:0:",
    JSON.stringify({ stdout: read.stdout, diagnostics: read.diagnostics.slice(0, 320) }));
// An `orElse` that retries: the browser module checks and evaluates the program with the compiler's own runtime, which has no
// unwinding versions of attempt and abandon (the WebAssembly platform has), and must not ask for them.
const retried = 'import "abla/io"\n\nvar stock: int by TVar(10)\n\nfun take(wanted: int): int = atomic {\n    atomic {\n        stock -= wanted\n        if (stock < 0) retry\n        wanted\n    } orElse { 0 }\n}\n\nfun main {\n    println("${take(4)} ${take(4)} ${take(4)}")\n}\n';
const retriedRun = await run(module, base, new Map([["main.ab", retried]]));
check("run: an orElse that retries", retriedRun.ok && retriedRun.stdout === "4 4 0\n",
    JSON.stringify({ stdout: retriedRun.stdout, diagnostics: retriedRun.diagnostics.slice(0, 200) }));
// A loop of 800,000 small objects: the module collects them (a Wasm module collects only when asked to, src/browser_main.ab), so it stays far
// below the 2.4 GB it took when nothing was collected.
const churn = 'import "abla/io"\n\nclass Node(val value: int, val next: Node?)\n\nfun sumList(node: Node?): int = if (node == null) 0 else node.value + sumList(node.next)\n\nfun churn(round: int): int {\n    var list: Node? = null\n    for (index in 0 until 40) list = Node(index + round, list)\n    sumList(list)\n}\n\nfun main: int {\n    var total = 0\n    for (round in 0 until 20000) total = total + churn(round)\n    println("total $total")\n    0\n}\n';
const churned = await run(module, base, new Map([["main.ab", churn]]));
check("run: garbage is collected", churned.ok && churned.stdout === "total 8015200000\n" && churned.memoryBytes < 1024 * 1024 * 1024, JSON.stringify({ status: churned.status, megabytes: Math.round(churned.memoryBytes / 1048576), diagnostics: churned.diagnostics.slice(0, 120) }));

// Limits of a run (the page runs a visitor's program in this module): output stops at its limit, a program that allocates without end stops
// at the memory limit of a bounded module, and both come back as ordinary failed runs, not as exceptions.
const bounded = await boundedCompiler(readFileSync(wasmPath));
const flood = 'import "abla/io"\n\nfun main: int {\n    var i = 0\n    while (i < 1000000) {\n        println("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")\n        i = i + 1\n    }\n    0\n}\n';
const flooded = await run(bounded, base, new Map([["main.ab", flood]]));
check("run: output stops at the limit", !flooded.ok && flooded.stdout.length <= 1048576 && flooded.stdout.length > 1000000 && /output passed 1048576 bytes/.test(flooded.diagnostics),
    JSON.stringify({ ok: flooded.ok, stdout: flooded.stdout.length, diagnostics: flooded.diagnostics.slice(-120) }));
const hungry = 'import "abla/io"\n\nfun main: int {\n    var all: array<string> = []\n    var i = 0\n    while (i < 100000000) {\n        all.append("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx$i")\n        i = i + 1\n    }\n    println("${all.size}")\n    0\n}\n';
let grown;
try { grown = await run(bounded, base, new Map([["main.ab", hungry]])); } catch (error) { grown = { ok: true, diagnostics: `threw ${error.message}`, memoryBytes: 0 }; }
check("run: allocation stops at the memory limit", !grown.ok && grown.memoryBytes <= 1073741824 && /memory|E_EVAL_STEP_LIMIT|limit/.test(grown.diagnostics),
    JSON.stringify({ ok: grown.ok, megabytes: Math.round(grown.memoryBytes / 1048576), diagnostics: grown.diagnostics.slice(-160) }));
const small = await run(bounded, base, new Map([["main.ab", fib]]));
check("run: a bounded module still runs a program", small.ok && small.stdout === "fib = 6765\n" && small.status === 3, JSON.stringify({ ok: small.ok, status: small.status }));

const cases = join(root, "tests/cases/wasm-browser-frontend");
for (const [name, status, stdout, mayRefuse = false] of [
    ["compiled-hello", 0, "hello from Wasm\n"],
    ["compiled-plain", 0, "Hello, Abla!\n"],
    ["compiled-answer", 0, "The answer is 42\n"],
    ["compiled-template", 0, "-9223372036854775808\nmax 9223372036854775807!\n" +
        "i = 0\nagain 0 -> 1 and -2\ni = 1\nagain 1 -> 2 and -1\ni = 2\nagain 2 -> 3 and 0\n"],
    ["compiled-loop", 7, ""],
    // Casts and unsigned formatting are outside the subset. If the guest
    // accepts one, its digits must agree with the CLI, even above 2^63.
    ["compiled-u64", 0, "9223372036854775809\n", true],
    ["compiled-named-u64", 0, "18446744073709551615\n", true],
    ["compiled-named-int", 0, "-3\n", true],
    ["compiled-u8", 0, "255\n", true],
    ["compiled-u16", 0, "65535\n", true],
    ["compiled-u32", 0, "4294967295\n", true],
]) {
    const source = readFileSync(join(cases, name + ".ab"));
    const compiled = await compileGuest(bounded, base, new Map([["main.ab", source]]));
    const guest = compiled.ok ? await runGuest(compiled.wasm, compiled.stdoutBudget) : null;
    if (mayRefuse && !compiled.ok) {
        check(`clean refusal ${name}`, compiled.wasm === null && compiled.stdout === "" &&
            compiled.stderr.includes("error[E_PLAYGROUND_WASM_UNSUPPORTED]"), compiled.stderr.trim());
    } else {
        check(`emit ${name}`, compiled.ok && compiled.wasm instanceof ArrayBuffer && compiled.stdout === "", compiled.stderr.trim());
        if (guest) check(`run ${name}`, guest.stdout === stdout && guest.status === status && guest.memoryBytes === 65536);
    }
    const cliOutput = wasiDirectory ? join(wasiDirectory, name + ".wasm") : "";
    if (cliOutput && existsSync(cliOutput)) {
        const cli = spawnSync("wasmtime", ["run", cliOutput], { encoding: "utf8", timeout: 30000 });
        check(`CLI WASI ${guest ? "parity" : "reference"} ${name}`, !cli.error &&
            cli.status === (guest?.status ?? status) && cli.stdout === (guest?.stdout ?? stdout),
            cli.error?.message ?? String(cli.stderr).trim());
    } else console.log(`skip CLI WASI parity ${name} (wasmtime or its comparison module is missing)`);
    if (!guest) continue;
    if (name === "compiled-template") {
        const capped = await runGuest(compiled.wasm, 5);
        check("guest output can stop inside a decimal", capped.status === 1 && capped.outputTruncated && capped.stdout === "-9223");
    }
    if (name === "compiled-hello") {
        const capped = await runGuest(compiled.wasm, 3);
        check("guest output obeys the remaining byte budget", capped.status === 1 && capped.outputTruncated && capped.stdout === "hel");
        const foreignImport = Buffer.from(compiled.wasm.slice(0));
        const namespace = foreignImport.indexOf("abla_playground");
        if (namespace >= 0) foreignImport[namespace] = 120;
        let rejected = false;
        try {
            await runGuest(foreignImport);
        } catch (error) {
            rejected = /Unexpected playground guest imports/.test(error.message);
        }
        check("guest denies a module requesting another import", namespace >= 0 && rejected);
        const oversized = Buffer.from(compiled.wasm.slice(0));
        const memory = oversized.indexOf(Buffer.from([5, 4, 1, 1, 1, 16]));
        let cappedMemory = false;
        if (memory >= 0) {
            oversized[memory + 4] = 17;
            oversized[memory + 5] = 17;
            try {
                await runGuest(oversized);
            } catch (error) {
                cappedMemory = error.message === "memory-limit";
            }
        }
        check("guest denies a valid module with more than 16 initial pages",
            memory >= 0 && WebAssembly.validate(oversized) && cappedMemory);
    }
}
const unsupported = await compileGuest(bounded, base, new Map([["main.ab",
    'fun main: int { var value = 7; value / 2 }\n',
]]));
check("compiled mode rejects operations outside its subset",
    !unsupported.ok && unsupported.wasm === null && /unsupported lowered operation/.test(unsupported.stderr),
    unsupported.stderr.trim());
for (const [source, status] of [
    ["fun main {}", 0],
    ["fun main: void { return }", 0],
    ["fun main { 7 }", 7],
]) {
    const compiled = await compileGuest(bounded, base, new Map([["main.ab", source + "\n"]]));
    const guest = compiled.ok && await runGuest(compiled.wasm, compiled.stdoutBudget);
    check(`compiled exit status for ${source}`, guest.status === status && guest.stdout === "", compiled.stderr.trim());
}
// Parameters are rejected by the common checker before the direct emitter.
const parameters = await compileGuest(bounded, base, new Map([["main.ab", "fun main(x: int): int = x\n"]]));
check("main parameters keep their semantic error", !parameters.ok && parameters.wasm === null &&
    parameters.stderr.includes("error[E_SEMANTIC]: `main` takes no parameters."), parameters.stderr.trim());
const refused = async (name, source, reason) => {
    const result = await compileGuest(bounded, base, new Map([["main.ab", source]]));
    check(name, !result.ok && result.wasm === null &&
        result.stderr.includes("error[E_PLAYGROUND_WASM_UNSUPPORTED]: " + reason), result.stderr.slice(0, 250));
};
await refused("compiled mode identifies the result type", 'fun main: string = "oops"\n', "`main` returns `string`");
await refused("compiled mode identifies project runtime initialization", "val value = 7\nfun main: int = value\n",
    "a global is initialized at run time");
await refused("compiled mode locates initialization in a library", 'import "abla/json"\nfun main {}\n',
    "a global is initialized at run time in `/stdlib/");

const ownPrint = await compileGuest(bounded, base, new Map([["main.ab",
    'fun println(text: string): int = 9\nfun main: int {\n    val n = 7\n    println("n = $n")\n}\n',
]]));
check("a user function named println is not a guest write", !ownPrint.ok && ownPrint.wasm === null &&
    ownPrint.stderr.includes("E_PLAYGROUND_WASM_UNSUPPORTED") && ownPrint.stderr.includes("`println` from `abla/io`"), ownPrint.stderr.slice(0, 180));
await refused("stored templates need the evaluator",
    'import "abla/io"\nfun main {\n    val n = 7\n    val message = "n = $n"\n    println(message)\n}\n',
    "pass a string literal or an integer template directly to `println` without storing it in a local");
await refused("only integer conversions are supported",
    'import "abla/io"\nfun main {\n    val flag = true\n    println("flag = $flag")\n}\n',
    "pass a string literal or an integer template directly to `println`");
const packed = (size) => `import "abla/io"\nfun main {\n    val n = 0 - 9223372036854775807 - 1\n    println("\${n}${"x".repeat(size)}")\n}\n`;
const fits = await compileGuest(bounded, base, new Map([["main.ab", packed(65515)]]));
const packedRun = fits.ok && await runGuest(fits.wasm, fits.stdoutBudget);
check("a minimum int cannot overwrite adjacent literal bytes", packedRun.status === 0 &&
    packedRun.stdout === "-9223372036854775808" + "x".repeat(65515) + "\n", fits.stderr.slice(0, 120));
await refused("decimal scratch must fit too", packed(65516), "literal data leaves fewer than 20 bytes");

// Compile-phase output counts against the guest's budget; the limits of the subset refuse instead of emitting; a loop that never ends is
// stopped by the page's deadline (#1139 area 11).
const noisy = await compileGuest(bounded, base, new Map([["main.ab",
    'import "abla/io"\n\nfun noise(): int {\n    println("compile-time noise")\n    1\n}\n\nfun main: int {\n    val k = #noise()\n    println("hi")\n    k\n}\n',
]]));
check("compile-phase stdout is subtracted from the guest's output budget",
    noisy.ok && noisy.stdout === "compile-time noise\n" && noisy.stdoutBudget === 1048576 - 19, JSON.stringify({ ok: noisy.ok, stdout: noisy.stdout, budget: noisy.stdoutBudget, stderr: noisy.stderr.slice(0, 100) }));
const longLiteral = await compileGuest(bounded, base, new Map([["main.ab", `import "abla/io"\n\nfun main: int {\n    println("${"x".repeat(70000)}")\n    0\n}\n`]]));
check("a literal that does not fit the 64 KiB memory is refused", !longLiteral.ok && longLiteral.wasm === null && /E_PLAYGROUND_WASM_UNSUPPORTED.*literal data exceeds/.test(longLiteral.stderr), longLiteral.stderr.slice(0, 120));
let manyLines = 'import "abla/io"\n\nfun main: int {\n';
for (let line = 0; line < 600; line++) manyLines += `    println("${"y".repeat(120)}")\n`;
manyLines += "    0\n}\n";
const crowded = await compileGuest(bounded, base, new Map([["main.ab", manyLines]]));
check("literals that together pass 64 KiB are refused", !crowded.ok && crowded.wasm === null && /E_PLAYGROUND_WASM_UNSUPPORTED.*literal data exceeds/.test(crowded.stderr), crowded.stderr.slice(0, 120));
let straight = "fun main: int {\n    var a = 1\n";
for (let line = 0; line < 3000; line++) straight += "    a = a + 1\n";
straight += "    a\n}\n";
await refused("a main with more than 4096 lowered instructions is refused", straight, "`main` is too large");
const spin = await compileGuest(bounded, base, new Map([["main.ab", "fun main: int {\n    var i = 0\n    while (i != 12345678901) {\n        i = i + 2\n    }\n    0\n}\n"]]));
check("an endless loop compiles to a guest", spin.ok && WebAssembly.validate(spin.wasm), spin.stderr.slice(0, 120));
if (spin.ok) {
    const stopped = await Promise.race([runGuestWithDeadline(spin.wasm, spin.stdoutBudget, { timeoutMilliseconds: 800, spawn: nodeGuestWorker }), new Promise((resolve) => setTimeout(() => resolve({ hung: true }), 6000))]);
    check("the page stops an endless loop at its deadline", stopped.timedOut === true, JSON.stringify(stopped));
}
const reader = 'import "abla/fs"\n\nfun size(): int = path("main.ab").readText().size\n\nfun main: int {\n    val n = #size()\n    n\n}\n';
const hostile = await compileGuest(bounded, base, new Map([["main.ab", reader], ["abla.toml", 'compileCapabilities = ["filesystem.read", "filesystem.write", "trusted.native"]\n']]));
check("a project's own abla.toml cannot grant the compile-time site a capability", !hostile.ok && hostile.wasm === null &&
    /^error\[E_SEMANTIC\]: The playground runs in your browser and has no access to your computer’s file system\./m.test(hostile.stderr) &&
    hostile.stderr.includes("ablac run main.ab") &&
    hostile.stderr.includes("Details\ncompile.effect-denied:filesystem.read:size->Path.readText") &&
    hostile.locations.some(d => d.code === "E_SEMANTIC" && d.message.includes("no access to your computer’s file system")),
    hostile.stderr.slice(0, 350));

process.exit(failed ? 1 : 0);
