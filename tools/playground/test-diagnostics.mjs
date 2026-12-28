// host.mjs locateDiagnostics, on the compiler's diagnostic lines as the browser front end prints them: a place given as
// `--> file:line:column` with the line and a caret, columns in characters after multi-byte text, the span's UTF-16 offsets
// (an editor's selection), a run-time error's frames by their own names, the run wrapper's lines left out, a standard-library
// place, a diagnostic with no place, and only plain data in the locations.
//   node tools/playground/test-diagnostics.mjs
import assert from "node:assert/strict";
import { boundedCompiler, compile, compileGuest, locateDiagnostics, run } from "./host.mjs";

const main = 'import "abla/io"\n\nfun pick(values: array<int>, at: int): int = values[at]\n\nfun main {\n    println("é ☃ $x")\n}\n';
const bytes = new TextEncoder().encode(main);
const offset = (text) => new TextEncoder().encode(main.slice(0, main.indexOf(text))).length;
const files = new Map([["main.ab", main]]);
const base = new Map([["/stdlib/abla/io/entry.ab", "fun println(text: string) {\n    write(text)\n}\n"]]);
const mangled = "__abla_module_70726f6a6563742f6d61696e2e6162__";

// Only evaluator refusals with a known effect or a bundled file module get
// the browser explanation. A name alone can belong to the user's program.
{
    const fs = "/stdlib/abla/fs/secure/entry.ab";
    const similar = "/stdlib/abla/csv/files/entry.ab";
    const library = new Map([[fs, ""], [similar, ""]]);
    const frame = path => "__abla_module_" + Buffer.from(path).toString("hex") + "__csvFile";
    const explain = (reason, harness = "/work/eval.ab") =>
        locateDiagnostics("error[E_SEMANTIC]: compile.effect-denied:" + reason, files, library, { harness }).text;
    const hint = /no access to your computer’s file system/;
    assert.match(explain("filesystem.write:main->save"), hint);
    assert.match(explain("trusted.native:main->" + frame(fs)), hint);
    assert.match(explain("trusted.native:main->csvFile->__ablaOpenRegularReader->linuxOpen"), /readStdin\(\) with csvReader/);
    const lines = explain("trusted.native:csvFile->fileLines->__ablaOpenRegularReader->linuxOpen");
    assert.match(lines, hint);
    assert.doesNotMatch(lines, /csvReader/);
    assert.doesNotMatch(explain("filesystem.read:main->read", ""), hint);
    for (const call of ["csvFile->linuxOpen", frame("project/main.ab"), frame(similar), frame("/stdlib/abla/fs/absent.ab")]) {
        assert.doesNotMatch(explain("trusted.native:main->" + call), hint);
    }
    assert.doesNotMatch(explain("filesystem.readOther:main"), hint);

    const client = explain("environment:evalWrap->main->httpIpv4Client");
    assert.match(client, /^error\[E_SEMANTIC\]: This operation.*cannot access the network.*ablac run main.ab/);
    assert.match(client, /Details\ncompile.effect-denied:environment/);
    const grant = "error[E_COMPILE_NATIVE_DENIED]: request #compilerGrant";
    const native = locateDiagnostics(grant, files, library, { harness: "/work/eval.ab" });
    assert.match(native.text, /^error\[E_COMPILE_NATIVE_DENIED\]: .*native operation.*ablac run main.ab/);
    assert.doesNotMatch(native.text, /#compilerGrant/);
    assert.equal(locateDiagnostics(grant, files, library).text, grant);

    const missing = 'error[E_NAME_NOT_IMPORTED]: missing import\nhelp: add: import "abla/io"\n' +
        "help: imports are strict by default, use --flat-imports";
    const hintOnly = locateDiagnostics(missing, files, library, { harness: "/work/eval.ab" }).text;
    assert.match(hintOnly, /import "abla\/io"/);
    assert.doesNotMatch(hintOnly, /--flat-imports/);
    assert.equal(locateDiagnostics(missing, files, library).text, missing);

    // Keep each chain after its own excerpt, even beside an unlocated denial.
    const read = "compile.effect-denied:filesystem.read:" + mangled + "main->read";
    const write = "compile.effect-denied:filesystem.write:main->save";
    const diagnostics = [
        "error[E_SEMANTIC]: " + read, "source[semantic]:/work/main.ab:0:6",
        "warning[W_OTHER]: unrelated", "error[E_SEMANTIC]: " + write, "source[semantic]:/work/eval.ab:0:1",
    ].join("\n");
    const { text, locations } = locateDiagnostics(diagnostics, files, library, { harness: "/work/eval.ab" });
    assert.ok(text.includes("^^^^^^\n\nDetails\n" + read + "\nwarning[W_OTHER]: unrelated\nerror[E_SEMANTIC]:"), text);
    assert.ok(text.endsWith("\n\nDetails\n" + write));
    assert.deepEqual(locations.map(place => [place.file, place.start, place.end]), [["main.ab", 0, 6], [null, null, null], [null, null, null]]);
}

// A semantic error after multi-byte characters on its line.
const xAt = offset("$x") + 1;
const semantic = locateDiagnostics(
    `error[E_SEMANTIC]: identifier:x@${xAt}\nsource[semantic]:/work/main.ab:${xAt}:${xAt + 1}\nhelp: declare it first`, files, base);
assert.deepEqual(semantic.locations, [{
    severity: "error", code: "E_SEMANTIC", message: `identifier:x@${xAt}`, file: "main.ab", line: 6, column: 19, endLine: 6,
    endColumn: 20, start: main.indexOf("$x") + 1, end: main.indexOf("$x") + 2, frames: [],
}]);
assert.equal(semantic.text, [
    `error[E_SEMANTIC]: identifier:x@${xAt}`,
    "  --> main.ab:6:19",
    "  |",
    '6 |     println("é ☃ $x")',
    "  |                   ^",
    "help: declare it first",
].join("\n"));
assert.equal(main.slice(semantic.locations[0].start, semantic.locations[0].end), "x", "start/end select the name in the editor's text");

// A run-time error: the failing expression, the functions it was in (module prefix gone), the wrapper's frame, site and note gone.
const index = offset("values[at]");
const runtime = locateDiagnostics([
    "note: the `#` site at /work/eval.ab:288 took 12.6 s (evaluator); ABLA_COMPILE_EVAL_TIMES=1 lists every site's time",
    "error[E_EVAL_OUT_OF_BOUNDS]: index 5 out of bounds for array of size 3",
    `source[eval]:/work/main.ab:${index}:${index + 10}`,
    `source[frame:${mangled}pick]:/work/main.ab:${offset("fun pick")}:${offset("\n\nfun main")}`,
    `source[frame:${mangled}main]:/work/main.ab:${offset("fun main")}:${bytes.length}`,
    "source[frame:evalWrap]:/work/eval.ab:146:271",
    "source[site]:/work/eval.ab:288:299",
].join("\n"), files, base, { harness: "/work/eval.ab" });
assert.equal(runtime.text, [
    "error[E_EVAL_OUT_OF_BOUNDS]: index 5 out of bounds for array of size 3",
    "  --> main.ab:3:46",
    "  |",
    "3 | fun pick(values: array<int>, at: int): int = values[at]",
    "  |                                              ^^^^^^^^^^",
    "  = note: in `pick`, declared at main.ab:3:1",
    "  = note: in `main`, declared at main.ab:5:1",
].join("\n"));
assert.deepEqual(runtime.locations[0].frames, [
    { name: "pick", file: "main.ab", line: 3, column: 1 },
    { name: "main", file: "main.ab", line: 5, column: 1 },
]);

// A type named with its module's prefix in a message reads as the type's name.
const argument = locateDiagnostics(`error[E_SEMANTIC]: function.argument:show@9:${mangled}Named:${mangled}Square`, files, base);
assert.equal(argument.locations[0].message, "function.argument:show@9:Named:Square");
assert.equal(argument.locations[0].file, null, "a diagnostic with no source line has no place");
assert.equal(argument.text, "error[E_SEMANTIC]: function.argument:show@9:Named:Square");

// A place in the standard library: its path under the library, without /stdlib/; a place in a file the host does not have stays out.
const library = locateDiagnostics("error[E_SEMANTIC]: x\nsource[semantic]:/stdlib/abla/io/entry.ab:32:37\nsource[semantic]:/elsewhere.ab:1:2",
    files, base);
assert.equal(library.locations[0].file, "abla/io/entry.ab");
assert.equal(library.locations[0].line, 2);
assert.match(library.text, /^ {2}--> abla\/io\/entry\.ab:2:5$/m);
assert.doesNotMatch(library.text, /elsewhere/);

// A span reaching past its line underlines to the line's end; a span at the end of the file has one caret.
const long = locateDiagnostics(`error[E_PARSE_X]: x\nsource[parser]:/work/main.ab:${offset("fun main")}:${bytes.length}`, files, base);
assert.match(long.text, /^ {2}\| \^{10}$/m);
const atEnd = locateDiagnostics(`error[E_PARSE_X]: x\nsource[parser]:/work/main.ab:${bytes.length}:${bytes.length}`, files, base);
assert.equal(atEnd.locations[0].line, 8);
assert.match(atEnd.text, /^ {2}\| \^$/m);

// A note's second place (`source[related]`) is printed under the note, and is never the diagnostic's own place.
const pickAt = offset("fun pick");
const noted = locateDiagnostics(`error[E_SEMANTIC]: x\nnote: \`pick\` is first declared here\nsource[related]:/work/main.ab:${pickAt}:${pickAt + 1}`,
    files, base);
assert.equal(noted.locations[0].file, null);
assert.match(noted.text, /^note: `pick` is first declared here\n {2}--> main\.ab:3:1$/m);

// Plain data only: what a worker posts to the page survives a structured clone unchanged.
for (const result of [semantic, runtime, argument, library, long, atEnd]) {
    assert.deepEqual(structuredClone(result.locations), result.locations);
    assert.ok(JSON.stringify(result.locations).length > 2);
}
console.log("playground diagnostics: places, frames, the wrapper's lines, library places and plain data");

// The evaluator's bounds in a playground user's words, and a run stopped with no place of its own placed at the function it was in.
{
    const { playgroundBounds } = await import("./host.mjs");
    const stopped = playgroundBounds([
        "error[E_EVAL_STEP_LIMIT]: compile-time evaluation ran past 50000000 steps (an endless loop?); adjust ABLA_EVAL_STEP_LIMIT; the native tier has no step limit",
        `source[frame:${mangled}main]:/work/main.ab:${offset("fun main")}:${bytes.length}`,
    ].join("\n"));
    assert.doesNotMatch(stopped, /ABLA_|native tier/);
    const placed = locateDiagnostics(stopped, files, base);
    assert.equal(placed.locations[0].message, "the program ran 50000000 steps without finishing (an endless loop?), where the playground stops a run");
    assert.deepEqual([placed.locations[0].file, placed.locations[0].line, placed.locations[0].start], ["main.ab", 5, main.indexOf("fun main")]);
    assert.match(playgroundBounds("error[E_EVAL_STACK_DEPTH]: compile-time evaluation used up the compiler's stack (x)"),
        /^error\[E_EVAL_STACK_DEPTH\]: the program's calls nested deeper than the playground allows/);
    // The engine's stack gave out first: the same error, once.
    assert.equal(playgroundBounds("", true).match(/E_EVAL_STACK_DEPTH/g).length, 1);
    assert.equal(playgroundBounds("error[E_EVAL_STACK_DEPTH]: compile-time evaluation used up the compiler's stack", true).match(/E_EVAL_STACK_DEPTH/g).length, 1);
    console.log("playground diagnostics: the step and depth bounds in the playground's words");
}

// A compiler-shaped Wasm module whose main does exactly what the supplied instructions say.
// This takes the actual host's instantiation and main-call paths without relying on an engine's
// stack threshold for a particular Abla program.
const compilerStub = (instructions) => boundedCompiler(Uint8Array.of(
    0, 97, 115, 109, 1, 0, 0, 0,
    1, 5, 1, 96, 0, 1, 127, // one function type: () -> i32
    3, 2, 1, 0, // main uses type 0
    5, 3, 1, 0, 1, // one page of memory, capped by boundedCompiler
    7, 17, 2, 6, 109, 101, 109, 111, 114, 121, 2, 0, 4, 109, 97, 105, 110, 0, 0, // memory and main exports
    10, instructions.length + 4, 1, instructions.length + 2, 0, ...instructions, 11,
), 4);
const failedGuest = async (instructions, base, status, code, message) => {
    const result = await compileGuest(await compilerStub(instructions), base, files);
    assert.deepEqual({ ok: result.ok, status: result.status, wasm: result.wasm }, { ok: false, status, wasm: null });
    assert.match(result.stderr, message);
    assert.deepEqual(result.locations.map(location => [location.code, location.file]), [[code, null]]);
};
const recursive = [16, 0]; // call main recursively
const lowering = await compile(await compilerStub(recursive), base, files);
assert.equal(lowering.status, 1);
assert.match(lowering.stderr, /^error\[E_PLAYGROUND_COMPILER_STACK\]:.*ran out of stack/m);
const evaluation = await run(await compilerStub(recursive), base, files);
assert.equal(evaluation.ok, false);
assert.deepEqual(evaluation.locations.map(location => location.code), ["E_EVAL_STACK_DEPTH"]);
await failedGuest(recursive, new Map(), 1, "E_PLAYGROUND_COMPILER_STACK", /compiler ran out of stack/);
await failedGuest([65, 7], new Map(), 7, "E_PLAYGROUND_COMPILER_EXIT", /exited with status 7/);
await failedGuest([65, 0], new Map(), 1, "E_PLAYGROUND_WASM_MISSING", /reported success.*WebAssembly module/);
await failedGuest([65, 0], new Map([["/.abla-browser-guest.wasm", new Uint8Array(0)]]), 1,
    "E_PLAYGROUND_WASM_MISSING", /wrote an empty WebAssembly module/);
console.log("playground compiler diagnostics: stack exhaustion, a silent exit, and missing or empty Wasm");
