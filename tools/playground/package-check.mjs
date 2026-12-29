// Checks an unpacked abla-playground package from its own files, as a page would use it:
//   node package-check.mjs <unpacked directory> [size limits JSON]
// The manifest's sizes and hashes match the files, the stdlib bundle loads over HTTP (served with Content-Encoding: br, as the site does), the
// module compiles, and the host runs a program with the compiler's evaluator.
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";
import { brotliCompress, constants } from "node:zlib";

const [directory, limitsJson = "{}"] = process.argv.slice(2);
const limits = { wasmBytes: 9 * 1048576, wasmBrotliBytes: 2 * 1048576, stdlibBytes: 1.2 * 1048576, ...JSON.parse(limitsJson) };
const fail = (message) => { console.error(`playground package: ${message}`); process.exit(1); };
const manifest = JSON.parse(readFileSync(join(directory, "manifest.json"), "utf8"));
if (manifest.format !== 1) fail(`unknown manifest format ${manifest.format}`);

for (const entry of [manifest.compiler, manifest.stdlib, ...manifest.host]) {
    const bytes = readFileSync(join(directory, entry.file));
    if (bytes.length !== entry.bytes) fail(`${entry.file} is ${bytes.length} bytes, the manifest says ${entry.bytes}`);
    if (createHash("sha256").update(bytes).digest("hex") !== entry.sha256) fail(`${entry.file} does not match its hash`);
}
if (!manifest.compiler.file.includes(manifest.compiler.sha256.slice(0, 16))) fail("the module's name does not carry its hash");
if (!manifest.stdlib.file.includes(manifest.stdlib.sha256)) fail("the bundle's name does not carry its hash");

const wasm = readFileSync(join(directory, manifest.compiler.file));
if (wasm.length > limits.wasmBytes) fail(`the module is ${wasm.length} bytes, over ${limits.wasmBytes}`);
if (manifest.stdlib.bytes > limits.stdlibBytes) fail(`the stdlib bundle is ${manifest.stdlib.bytes} bytes, over ${limits.stdlibBytes}`);

// Compress on a worker while the main thread validates and runs the Wasm.
const compressedSize = promisify(brotliCompress)(wasm, {
    params: { [constants.BROTLI_PARAM_QUALITY]: 11, [constants.BROTLI_PARAM_SIZE_HINT]: wasm.length },
}).then(bytes => {
    if (bytes.length > limits.wasmBrotliBytes) fail(`the module is ${bytes.length} bytes with brotli, over ${limits.wasmBrotliBytes}`);
    return bytes.length;
}, error => fail(`Brotli compression failed: ${error.message}`));

const server = createServer((request, response) => {
    const file = join(directory, request.url.slice(1));
    try {
        const body = readFileSync(file);
        const headers = { "Content-Type": "application/octet-stream" };
        if (file.endsWith(".br")) headers["Content-Encoding"] = "br";
        response.writeHead(200, headers);
        response.end(body);
    } catch { response.writeHead(404); response.end(); }
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
try {
    const { loadStdlib } = await import(pathToFileURL(join(directory, "stdlib-bundle.mjs")));
    const host = await import(pathToFileURL(join(directory, "host.mjs")));
    const stdlib = await loadStdlib(`http://127.0.0.1:${server.address().port}/${manifest.stdlib.file}`);
    const module = await WebAssembly.compile(wasm);
    const source = 'import "abla/io"\n\nfun main: int {\n    println("package ok")\n    7\n}\n';
    const base = host.createBase(stdlib);
    const run = (source, files = []) => host.run(module, base, new Map([["main.ab", source], ...files]));
    const result = await run(source);
    if (!result.ok || result.stdout !== "package ok\n" || result.status !== 7) fail(`the program ran as ${JSON.stringify({ ok: result.ok, status: result.status, stdout: result.stdout, diagnostics: result.diagnostics.slice(0, 200) })}`);
    // The bounded module the page loads (its memory comes from the host, capped) runs the same program.
    const boundedModule = await host.boundedCompiler(wasm);
    const boundedRun = await host.run(boundedModule, base, new Map([["main.ab", source]]));
    if (!boundedRun.ok || boundedRun.stdout !== "package ok\n" || boundedRun.status !== 7) fail(`the bounded module ran as ${JSON.stringify({ ok: boundedRun.ok, status: boundedRun.status, stdout: boundedRun.stdout })}`);
    // abla/text/render imports abla/io under an alias. Even the wrapper's
    // own eprintln must still reach the provider, never the native body.
    const point = await run(`import "abla/io"
import "abla/text/render"
class Point(val x: int, val y: int) : Text {
    fun text(): string = "(\${x}, \${y})"
}
fun main {
    val point = Point(3, 4)
    println("start at $point")
}
`);
    if (!point.ok || point.stdout !== "start at (3, 4)\n") fail("Point: " + point.diagnostics);
    const streams = await host.run(boundedModule, base, new Map([
        ["main.ab", `import "abla/io" as io
import "./other.ab"
fun main: int {
    io.print("Hello ")
    io.println(io.readLine())
    io.eprint("error ")
    io.eprintln("stream")
    other()
    42
}
`],
        ["other.ab", 'import "abla/io" as console\nfun other { console.println("other") }\n'],
    ]), { stdin: "Ada\n" });
    if (!streams.ok || streams.status !== 42 || streams.stdout !== "Hello Ada\nother\n" ||
        streams.diagnostics !== "error stream") fail("aliased streams: " + JSON.stringify(streams).slice(0, 800));
    for (const path of ["io.ab", "local/abla/io/entry.ab"]) {
        const local = await run(`import "./${path}" as io
fun main: int = io.println("local")
`, [[path, 'fun println(value: string): int = if (value == "local") 37 else 1\n']]);
        if (!local.ok || local.status !== 37 || local.stdout !== "") fail(`user ${path}: ${JSON.stringify(local).slice(0, 600)}`);
    }
    // A build function queues work. It must not report a successful run
    // when no native driver will produce the requested file.
    const build = new Map([
        ["main.ab", 'import "abla/wasm/build"\nval built = #wasmBuildModule("split", "share.ab", "split.wasm", fast = true, cache = false)\nfun main: int = if (built) 0 else 1\n'],
        ["share.ab", '@export("share")\nfun share(n: int): int = n\n'],
    ]);
    for (const result of [await host.run(boundedModule, base, build), await host.compileGuest(boundedModule, base, build)]) {
        const text = result.diagnostics ?? result.stderr;
        if (result.ok || !result.status || !text.includes("E_BUILD_COMMAND_UNSUPPORTED") ||
            !text.includes("ablac build main.ab")) fail("unsupported build: " + text);
    }
    // The evaluator aliases main.ab. The direct emitter doesn't. Two errors
    // with the same code and name still need their own types and UTF-16 ranges.
    const syntax = new Map([["main.ab", "fun main: int = 2 +\n"]]);
    for (const result of [await host.run(boundedModule, base, syntax), await host.compileGuest(boundedModule, base, syntax)]) {
        if (result.locations[0]?.message !== "The `+` operator needs a value on its right.")
            fail("the parser sentence did not reach the marker");
    }
    const elements = new Map([["main.ab", 'fun main { val xs = [1, "s", true] }\n']]);
    for (const result of [await host.run(boundedModule, base, elements), await host.compileGuest(boundedModule, base, elements)]) {
        const [first, second] = result.locations;
        if (!first?.message.includes("both `int` and `string`") || !second?.message.includes("both `int` and `bool`"))
            fail("the array elements lost their separate sentences");
    }
    const bad = 'fun main {\n    // 🍋\n    var n = 0\n    n = "x"\n    n = true\n}\n';
    const files = new Map([["main.ab", bad]]);
    const evaluated = await host.run(boundedModule, base, files);
    if (!evaluated.stderr.includes("error[E_SEMANTIC]: assignment.type:n@") || evaluated.stderr.includes("detail:"))
        fail("the evaluator lost its canonical report");
    // A cut-off report cannot publish a display copy, even halfway through the second record.
    const options = { entry: "main.ab", display: true };
    const full = await host.compile(boundedModule, base, files, options);
    const cut = await host.compile(boundedModule, base, files, { ...options, outputLimit: full.stderr.lastIndexOf("assignment.type:") + 5 });
    if (!cut.outputTruncated || !full.stderr.startsWith(cut.stderr) || cut.vfs.read("/.abla-browser-display")?.length > 1)
        fail("a partial report replaced compiler stderr");
    const direct = await host.compileGuest(boundedModule, base, files);
    for (const [result, text] of [[evaluated, evaluated.diagnostics], [direct, direct.stderr]]) {
        const [first, second] = result.locations;
        if (result.ok || result.locations.length !== 2 || !first.message.endsWith("a `string`.") ||
            !second.message.endsWith("a `bool`.") || first.start !== bad.indexOf('n = "') ||
            second.start !== bad.indexOf("n = true") || !text.includes(first.message) || !text.includes(second.message) ||
            !text.includes("help: To read a number") || text.match(/^detail: assignment\.type:n@/gm)?.length !== 2)
            fail("display sentences and markers: " + text);
    }
    if (manifest.host.some(entry => entry.file === "guest-worker.mjs")) {
        const { runGuest } = await import(pathToFileURL(join(directory, "guest.mjs")));
        const compiled = await host.compileGuest(boundedModule, base, new Map([["main.ab", source]]));
        if (!compiled.ok) fail(`the packed direct emitter failed: ${compiled.stderr}`);
        const guest = await runGuest(compiled.wasm, compiled.stdoutBudget);
        if (guest.status !== 7 || guest.stdout !== "package ok\n" || guest.memoryBytes !== 65536) {
            fail(`the packed direct guest ran as ${JSON.stringify(guest)}`);
        }
    }
    for (const [signature, tail, status] of [["fun main(): i64", "7", 7], ["fun main", "return", 0]]) {
        const output = await run(`import "abla/io"\n${signature} { println("main ran"); ${tail} }\n`);
        if (!output.ok || output.status !== status || output.stdout !== "main ran\n") {
            fail(`${signature} should report status ${status}: ${JSON.stringify(output)}`);
        }
    }
    const fileMessage = "The playground runs in your browser and has no access to your computer’s file system.";
    for (const [source, reason, csv = false] of [
        ['import "abla/fs"\nfun main(): int = path("notes.txt").readText().size\n', "compile.effect-denied:filesystem.read"],
        ['import "abla/compiler"\n#compilerGrant("filesystem.read")\nfun main: int = 0\n', "compile.capability-not-authorized:filesystem.read"],
        ['import "abla/csv/file"\nimport "abla/fs"\nfun main {\n    // 🍵\n    val opened = csvFile(Path("people.csv"))\n    val other = csvFile(Path("people.csv"))\n}\n', "compile.effect-denied:trusted.native", true],
    ]) {
        const denied = await run(source, [["people.csv", "name\nAda\n"]]);
        const chain = /^error\[E_SEMANTIC\]: (.+)$/m.exec(denied.stderr)?.[1];
        const place = denied.locations[0];
        if (denied.ok || denied.status !== 1 || !chain?.startsWith(reason) ||
            !denied.diagnostics.includes("Details\n" + chain) || !denied.diagnostics.includes(fileMessage) ||
            !denied.diagnostics.includes("Run this program locally with ablac run main.ab") ||
            /authorize it|^help:.*#compilerGrant/m.test(denied.diagnostics) || denied.diagnostics.includes("csvReader(text)") !== csv ||
            denied.diagnostics.includes("paste the CSV into standard input") !== csv ||
            (csv && (place.file !== "main.ab" || place.start !== source.indexOf("csvFile(") ||
                source.slice(place.start, place.end) !== 'csvFile(Path("people.csv"))' || !place.message.startsWith(fileMessage)))) {
            fail(`missing file guidance for ${reason} in ${denied.diagnostics}`);
        }
    }
    const lines = await run('import "abla/io/lines"\nimport "abla/fs"\nfun main { val opened = fileLines(Path("notes.txt")) }\n');
    if (lines.ok || !lines.diagnostics.includes(fileMessage) || lines.diagnostics.includes("csvReader(text)")) {
        fail(`missing file guidance for fileLines in ${lines.diagnostics}`);
    }
    for (const body of ["fun main: int = linuxProcessId()", "fun csvFile(): int = linuxProcessId()\nfun main: int = csvFile()"]) {
        const denied = await run('import "abla/sys/linux"\n' + body + "\n");
        if (denied.ok || !denied.diagnostics.includes("compile.effect-denied:trusted.native") || denied.diagnostics.includes(fileMessage)) {
            fail(`unexpected native diagnostic in ${denied.diagnostics}`);
        }
    }
    const pure = await run("fun csvFile(): int = 0\nfun main: int = csvFile()\n");
    if (!pure.ok || pure.status !== 0 || pure.diagnostics.includes(fileMessage)) fail("local csvFile should run normally");
    const importsPricing = 'import "pricing.ab" as pricing\nfun main(): int = pricing.price()\n';
    const pricing = ["pricing.ab", "fun price(): int = 7\n"];
    const hint = "This run received only the editor file";
    const missing = await run(importsPricing);
    if (missing.ok || !missing.diagnostics.includes("E_IMPORT_NOT_FOUND") || !missing.diagnostics.includes(hint)) {
        fail(`missing companion-file guidance in ${missing.diagnostics}`);
    }
    const supplied = await run(importsPricing, [pricing]);
    if (!supplied.ok || supplied.status !== 7 || supplied.diagnostics.includes(hint)) {
        fail(`the companion file did not resolve: ${JSON.stringify(supplied)}`);
    }
    const missingStdlib = await run('import "abla/missing_playground_module"\nfun main: int = 0\n');
    if (missingStdlib.ok || !missingStdlib.diagnostics.includes("E_IMPORT_NOT_FOUND") || missingStdlib.diagnostics.includes(hint)) {
        fail(`unexpected companion-file guidance for a missing standard module: ${missingStdlib.diagnostics}`);
    }
    // The browser's compiler does not build kernels: each @kernel function is refused once, naming itself, and a program
    // that calls none of them is untouched.
    const kernels = await run([
        'import "abla/kernel"', 'import "abla/io"', "",
        "@kernel", "fun first(out: KernelU32Buffer, n: int) {", "    val i = kernelGlobalId()", "    if (i < n) out.store(i, i)", "}", "",
        "@kernel", "fun second(out: KernelU32Buffer, n: int) {", "    val i = kernelGlobalId()", "    if (i < n) out.store(i, 2 * i)", "}", "",
        'fun main { println("not reached") }', ""].join("\n"));
    const refused = kernels.diagnostics.split("\n").filter((line) => line.startsWith("detail: kernel.unavailable:"));
    if (kernels.ok || refused.length !== 2 || !refused[0].startsWith("detail: kernel.unavailable:first:") ||
        !refused[1].startsWith("detail: kernel.unavailable:second:") ||
        !kernels.diagnostics.includes("The browser cannot compile kernel `first`") ||
        !kernels.diagnostics.includes("The browser cannot compile kernel `second`")) {
        fail(`a @kernel function is not refused once each as built by ablac: ${JSON.stringify(refused)}\n${kernels.diagnostics.slice(0, 800)}`);
    }
    const single = await run('import "abla/kernel"\n@kernel\nfun clear(data: KernelU32Buffer) { data.store(kernelGlobalId(), 0) }\nfun main {}\n');
    if (single.ok || !single.diagnostics.includes("The browser cannot compile kernel `clear`") ||
        !single.diagnostics.includes("detail: kernel.unavailable:clear:")) {
        fail(`missing kernel name in the refusal: ${single.diagnostics.slice(0, 800)}`);
    }
    // Where each error is (host.mjs locateDiagnostics): a parse error, a semantic error, a run-time error with the functions it was in
    // (at their own declarations, though the wrapper imports main.ab under an alias and so rewrites its names), and an error in a
    // companion file, each as `--> file:line:column` in the text and as a location; the wrapper's eval.ab never shows.
    const located = async (label, source, companions, file, line, column, frames = []) => {
        const result = await run(source, companions);
        const first = result.locations?.[0];
        if (result.ok || !first || first.file !== file || first.line !== line || first.column !== column ||
            JSON.stringify(first.frames.map((frame) => [frame.name, frame.line])) !== JSON.stringify(frames) ||
            !result.diagnostics.includes(`  --> ${file}:${line}:${column}`) || /eval\.ab|evalWrap|__abla_module_/.test(result.diagnostics)) {
            fail(`${label}: the error is not placed at ${file}:${line}:${column} ${JSON.stringify(frames)}: ${JSON.stringify(result.locations)}\n${result.diagnostics}`);
        }
    };
    await located("parse error", 'import "abla/io"\n\nfun main {\n    println("a"\n}\n', [], "main.ab", 5, 1);
    await located("semantic error", 'import "abla/io"\n\nfun main {\n    println([5])\n}\n', [], "main.ab", 4, 13);
    await located("run-time error",
        'import "abla/io"\n\nfun pick(values: array<int>, at: int): int = values[at]\n\nfun main {\n    println("${pick([1, 2, 3], 5)}")\n}\n',
        [], "main.ab", 3, 46, [["pick", 3], ["main", 5]]);
    await located("companion file", 'import "pricing.ab" as pricing\nfun main(): int = pricing.price()\n',
        [["pricing.ab", 'fun price(): int {\n    val unused = 1\n    return "seven"\n}\n']], "pricing.ab", 3, 5);
    // A recursion without end stops at the playground's depth bound as E_EVAL_STACK_DEPTH, placed in the program, in the bounded
    // module the page runs (the engine's own stack once gave out first, a RangeError with no place); the output streams as written.
    const streamed = [];
    const deep = await host.run(boundedModule, base, new Map([["main.ab",
        'import "abla/io"\n\nfun down(n: int): int = if (n == 0) 0 else 1 + down(n - 1)\n\nfun main {\n    println("started")\n    println("${down(10000000)}")\n}\n']]),
        { onStdout: (text) => streamed.push(text) });
    if (deep.ok || !/^error\[E_EVAL_STACK_DEPTH\]: the program's calls nested deeper/m.test(deep.diagnostics) || deep.locations?.[0]?.file !== "main.ab" ||
        deep.locations[0].line !== 3 || deep.locations[0].frames[0]?.name !== "down") {
        fail(`a deep recursion did not stop at the depth bound in main.ab: ${JSON.stringify(deep.locations)}\n${deep.diagnostics.slice(0, 600)}`);
    }
    if (streamed.join("") !== "started\n" || deep.stdout !== "started\n") fail(`the output did not stream: ${JSON.stringify(streamed)}`);
    // The guest compile names no depth bound, and the module takes the playground's own when none is named (src/browser_main.ab): a `#`
    // recursion of 100000 calls is E_EVAL_STACK_DEPTH placed in main.ab, not the engine's stack overflow (which left "No playground Wasm
    // module was produced." and no place).
    const compileTime = await host.compileGuest(boundedModule, base, new Map([["main.ab",
        "compile fun down(n: int): int = if (n == 0) 0 else down(n - 1) + 1\n\nfun main: int = if (#down(100000) > 0) 0 else 1\n"]]));
    if (compileTime.ok || !/error\[E_EVAL_STACK_DEPTH\]/.test(compileTime.stderr) || !/main\.ab/.test(compileTime.stderr)) {
        fail(`a deep # recursion did not stop at the depth bound in main.ab:\n${compileTime.stderr.slice(0, 600)}`);
    }
    const brotli = await compressedSize;
    console.log(`playground package ${manifest.version}: module ${(wasm.length / 1048576).toFixed(2)} MB (${(brotli / 1048576).toFixed(2)} MB brotli), stdlib bundle ${(manifest.stdlib.bytes / 1048576).toFixed(2)} MB; hashes match, the bundle loads over HTTP, a program runs`);
} finally {
    server.close();
}
