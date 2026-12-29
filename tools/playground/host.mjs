// Runs the compiler's front end (src/browser_main.ab built for wasm32) in a worker or in Node: the browser host's imports over an
// in-memory file system. One compilation per instance: the compiler keeps its state in its own heap, so each compile starts from a
// fresh instance of the module the page compiled once.
import { Vfs, createSyscalls } from "./vfs.mjs";
import { withBoundedMemory } from "./wasm-memory.mjs";

// The most output (bytes of descriptor 1, and of descriptor 2) one run keeps: a program that prints without end would otherwise build
// strings of hundreds of megabytes in the worker and hand them to the page. At the limit the run stops.
export const outputLimitBytes = 1048576;
// The most linear memory (64 KiB pages) a compiler instance may grow to: 1 GiB. A program that allocates without end stops at the limit
// instead of taking the tab's whole memory (the evaluator's step limit comes much later for allocation loops).
export const compilerMemoryPages = 16384;
// The evaluator's nesting bound for a run (browser_main.ab reads it from /.abla-eval-depth-limit): the host engine's own stack holds
// each level's wasm frames and gives out before the wasm stack the evaluator measures. Measured on the release module (2026-11-29):
// a Chrome worker's stack gave out between 1000 and 1200 levels, Node's between 2000 and 2500; at 800 a Chrome worker stops a plain,
// a local-heavy, an object-building and a `when` recursion as E_EVAL_STACK_DEPTH, and runs a recursion 250 calls deep. A deeper one
// past an engine's stack is still reported (compile's stackOverflow).
export const evalDepthLimit = 800;
const compilerStackError = "error[E_PLAYGROUND_COMPILER_STACK]: The browser compiler ran out of stack before it could finish compiling.";

// The compiler module with its linear memory bounded: `bytes` are the module's Wasm bytes. Returns what `compile` takes in place of a
// WebAssembly.Module; each compilation then gets its own memory capped at `pages`.
export async function boundedCompiler(bytes, pages = compilerMemoryPages) {
    const bounded = withBoundedMemory(bytes instanceof ArrayBuffer ? bytes : bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength), pages);
    return { module: await WebAssembly.compile(bounded.binary), initial: bounded.initial, maximum: bounded.maximum };
}

// `stdlib`: Map<path under /stdlib, Uint8Array>; the compiler reads it at /stdlib/... (its toolchain root is "." and the working
// directory "/"). `files`: Map<path under /work, Uint8Array|string> for the program.
export function createBase(stdlibFiles) {
    const base = new Map();
    for (const [path, data] of stdlibFiles) base.set(`/stdlib/${path}`.replace(/\/+/g, "/"), data);
    return base;
}

const displayFile = "/.abla-browser-display";
const reportLine = /^errors=\d+ parser=\d+ extension=\d+ semantic=\d+ ir=\d+$/;

// Only the compiler's final report has a display copy. Never replace program
// stderr, a partial report, or output from a compiler without this feature.
function displayLines(result, lines, report) {
    if (report < 0 || !result.status || result.outputTruncated || result.memoryLimit || result.stackOverflow) return lines;
    const bytes = result.vfs.read(displayFile);
    if (!bytes || bytes.length > outputLimitBytes + 8) return lines;
    const start = bytes.indexOf(10) + 1;
    const decoder = new TextDecoder();
    if (start < 2 || start > 8 || decoder.decode(bytes.subarray(0, start - 1)) !== String(bytes.length - start)) return lines;
    return lines.slice(0, report + 1).concat(decoder.decode(bytes.subarray(start)).split("\n"));
}

export async function compile(module, base, files, options = {}) {
    const vfs = new Vfs(base);
    const encoder = new TextEncoder();
    // The program lives in /work (its project, and the working directory) unless `root` says another directory; "/" puts it at the file system root.
    const root = options.root ?? "/work"; // (`cwd` is the working directory, `root` by default)
    const at = (path) => (root === "/" ? `/${path}` : `${root}/${path}`);
    for (const [path, data] of files) vfs.put(at(path), typeof data === "string" ? encoder.encode(data) : data);
    let memory;
    const unknown = {};
    const output = { 1: "", 2: "" };
    const outputBytes = { 1: 0, 2: 0 };
    const decoder = new TextDecoder();
    class Exit extends Error {
        constructor(code) { super(`exit ${code}`); this.code = code; }
    }
    const outputLimit = options.outputLimit ?? outputLimitBytes;
    let outputTruncated = false;
    if (options.entry) vfs.put("/work/entry", encoder.encode(at(options.entry)));
    if (options.display) vfs.put(displayFile, encoder.encode("1"));
    if (options.evaluation) vfs.put("/.abla-browser-evaluation", encoder.encode("1"));
    if (options.emitGuest) vfs.put("/.abla-browser-emit", encoder.encode("wasm"));
    if (options.evalDepthLimit > 0) vfs.put("/.abla-eval-depth-limit", encoder.encode(String(options.evalDepthLimit)));
    const fileCalls = createSyscalls(vfs, () => memory, { cwd: options.cwd ?? root, stdin: options.stdin, unknown: (n) => { unknown[n] = (unknown[n] ?? 0) + 1; } });
    const heap = () => new Uint8Array(memory.buffer);
    const address = (value) => Number(BigInt.asUintN(32, BigInt(value)));
    // The module's one host import, abla_host.syscall: the calls that leave the file system are the page's (output, exit, the clocks,
    // random bytes); the rest are files.
    const syscall = (number, a0, a1, a2, a3, a4, a5) => {
        switch (Number(number)) {
            case 1: { // write: descriptors 1 and 2 are the page's output, the others files
                const fd = Number(a0);
                if (!(fd in output)) break;
                const length = Number(a2);
                const kept = Math.max(0, Math.min(length, outputLimit - outputBytes[fd]));
                const text = decoder.decode(heap().subarray(address(a1), address(a1) + kept));
                output[fd] += text;
                // The program's output as it is written (a worker posts it to the page), not only at the end.
                if (fd === 1 && text !== "" && options.onStdout) options.onStdout(text);
                outputBytes[fd] += kept;
                if (kept < length) {
                    outputTruncated = true;
                    throw new Exit(1);
                }
                return BigInt(length);
            }
            case 60: case 231: throw new Exit(Number(a0));
            case 228: { // clock_gettime(clock, timespec): the real-time clock is the wall clock, the others the monotonic one
                const nanoseconds = Number(a0) === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
                const view = new DataView(memory.buffer);
                view.setBigInt64(address(a1), nanoseconds / 1000000000n, true);
                view.setBigInt64(address(a1) + 8, nanoseconds % 1000000000n, true);
                return 0n;
            }
            case 318: crypto.getRandomValues(heap().subarray(address(a0), address(a0) + Number(a1))); return a1;
        }
        return fileCalls(number, a0, a1, a2, a3, a4, a5);
    };
    const abla_host = { syscall };
    // C functions the compiler's process and string code name: no child process here, and strlen of a C string.
    const env = {
        fork: () => -1,
        strlen: (address) => { const heap = new Uint8Array(memory.buffer); let end = address >>> 0; while (heap[end]) end++; return end - (address >>> 0); },
    };
    // A bounded module (boundedCompiler) takes its memory from the host, capped; a plain WebAssembly.Module brings its own, unbounded.
    const bounded = module instanceof WebAssembly.Module ? null : module;
    const imports = { abla_host, env };
    if (bounded) imports.env = { ...env, memory: new WebAssembly.Memory({ initial: bounded.initial, maximum: bounded.maximum }) };
    const instance = await WebAssembly.instantiate(bounded ? bounded.module : module, imports);
    memory = instance.exports.memory;
    let status;
    let memoryLimit = false;
    let stackOverflow = false;
    try { status = instance.exports.main(); } catch (error) {
        if (error instanceof Exit) status = error.code;
        // The compiler trapped with its memory more than half way to the limit: its allocator could not grow it further.
        else if (bounded && error instanceof WebAssembly.RuntimeError && memory.buffer.byteLength >= bounded.maximum * 32768) { status = 1; memoryLimit = true; }
        // The engine's own stack gave out under a depth the evaluator did not stop first: reported, not thrown.
        // (V8 throws a RangeError, SpiderMonkey an InternalError, "too much recursion".)
        else if ((error instanceof RangeError && /call stack/i.test(error.message)) ||
            (error?.name === "InternalError" && /too much recursion/i.test(error.message))) { status = 1; stackOverflow = true; }
        else throw error;
    }
    const stderr = stackOverflow && !options.evaluation
        ? [output[2].trimEnd(), compilerStackError].filter(Boolean).join("\n")
        : output[2];
    return { status, stdout: output[1], stderr, stdoutBytes: outputBytes[1], vfs, unknown, memoryBytes: memory.buffer.byteLength, outputTruncated, memoryLimit, stackOverflow };
}

// The evaluator can report a native effect for a file operation. Check the
// compiler's module identity before demangling, not a name a program is likely to use.
function capabilityHint(message, base) {
    const denial = /^compile\.(?:effect-denied|capability-not-authorized):([^:@]+)(?::(.*)|@\d+)?$/.exec(message);
    if (!denial) return "";
    let file = denial[1] === "filesystem.read" || denial[1] === "filesystem.write";
    let csv = false;
    const frames = (denial[2] ?? "").split("->");
    // csvFile and fileLines share a public opener, which has no module identity. Only a program that
    // picks its internal name for its own function could get this hint by mistake.
    const opener = frames.indexOf("__ablaOpenRegularReader");
    if (opener > 0) {
        file = true;
        csv = frames[opener - 1] === "csvFile";
    }
    for (const frame of frames) {
        const id = /^__abla_module_((?:[0-9a-f]{2})+)__/.exec(frame)?.[1];
        if (!id) continue;
        const path = id.replace(/../g, byte => String.fromCharCode(parseInt(byte, 16)));
        if (!base.has(path)) continue;
        if (path.startsWith("/stdlib/abla/fs/")) file = true;
        if (path.startsWith("/stdlib/abla/csv/file/")) csv = true;
    }
    if (!file && !csv) {
        return "This operation is unavailable in the playground. Programs here can read standard input, " +
            "use clocks and draw random bytes, but cannot access the network, system environment or native calls. " +
            "Save your files locally and run ablac run main.ab.";
    }
    return "The playground runs in your browser and has no access to your computer’s file system. " +
        (csv ? "You can paste the CSV into standard input and use readStdin() with csvReader(text). " : "") +
        "Run this program locally with ablac run main.ab.";
}

// The compiler's diagnostics as the page shows them, and where each one is. The compiler names a place as `source[kind]:path:begin:end`
// (byte offsets into the file); this gives it as the command line does (`--> main.ab:4:18`, with the line and a caret under the span),
// the program's paths without /work/ (the standard library's without /stdlib/), the functions a run-time error was in by their own
// names (not the `__abla_module_<hex>__` prefix of an imported module), and leaves out the run wrapper's own lines (`harness`, eval.ab).
// `files`: Map<path under /work, string|Uint8Array>; `base`: createBase's map, for places in the standard library. Returns
// {text, locations}: each location {severity, code, message, file, line, column, endLine, endColumn, start, end, frames}, with
// line and column counted from 1 (a column in characters, as the command line counts), `start`/`end` the span's offsets in the file's
// text as JavaScript counts them (UTF-16, what an editor selects), and `frames` [{name, file, line, column}] innermost first; `file` is
// null for a diagnostic with no place. Only strings, numbers and null: plain data for a worker's message.
// The compiled guest has the same capability restrictions as the evaluator
// but no wrapper. Keep its own files (even an eval.ab) in the locations.
export function locateDiagnostics(diagnostics, files, base = new Map(), { harness = "", guest = false } = {}) {
    const encoder = new TextEncoder();
    const decoder = new TextDecoder();
    const sources = new Map();
    const sourceOf = (path) => {
        if (!sources.has(path)) {
            let data = path.startsWith("/work/") ? files.get(path.slice(6)) : path.startsWith("/stdlib/") ? base.get(path) : undefined;
            if (typeof data === "string") data = encoder.encode(data);
            sources.set(path, data instanceof Uint8Array ? data : null);
        }
        return sources.get(path);
    };
    const shown = (path) => path.startsWith("/work/") ? path.slice(6) : path.startsWith("/stdlib/") ? path.slice(8) : path;
    const demangle = (text) => text.replace(/__abla_module_[0-9a-f]+__/g, "");
    // Line, column and the UTF-16 offset of byte `offset` in `bytes`.
    const place = (bytes, offset) => {
        const at = Math.max(0, Math.min(offset, bytes.length));
        let line = 1;
        let lineBegin = 0;
        for (let index = 0; index < at; index++) if (bytes[index] === 10) { line++; lineBegin = index + 1; }
        let column = 1;
        for (let index = lineBegin; index < at; index++) if ((bytes[index] & 192) !== 128) column++;
        return { line, column, lineBegin, utf16: decoder.decode(bytes.subarray(0, at)).length };
    };
    const lines = diagnostics.split("\n");
    const out = [];
    const locations = [];
    let current = null;
    let details = "";
    for (const raw of lines) {
        const header = /^(error|warning)\[([A-Z0-9_]+)\]: ?(.*)$/.exec(raw);
        if (header) {
            if (details) out.push(details);
            const native = harness && header[1] === "error" && header[2] === "E_COMPILE_NATIVE_DENIED";
            const hint = native ? "This program needs a native operation the browser cannot perform. Save your files locally and run ablac run main.ab."
                : (guest || harness) && header[1] === "error" && header[2] === "E_SEMANTIC" ? capabilityHint(header[3], base) : "";
            details = hint && !native ? `\nDetails\n${header[3]}` : "";
            current = { severity: header[1], code: header[2], message: hint || demangle(header[3]), file: null, line: null, column: null,
                endLine: null, endColumn: null, start: null, end: null, frames: [] };
            locations.push(current);
            out.push(hint ? `error[${header[2]}]: ${hint}` : demangle(raw));
            continue;
        }
        const source = /^source\[([^\]]*)\]:(.*):(\d+):(\d+)$/.exec(raw);
        if (!source) {
            // The wrapper's own notes (the time its `#` site took) are not the program's.
            if (harness && raw.includes(harness)) continue;
            // Preserve the import to paste, but the page has no CLI flags or editable manifest.
            if (harness && current?.code === "E_NAME_NOT_IMPORTED" &&
                raw.startsWith("help: imports are strict by default") && raw.includes("--flat-imports")) continue;
            if (details && raw.startsWith("help:")) continue;
            out.push(demangle(raw));
            continue;
        }
        const [, kind, path, beginText, endText] = source;
        if (harness && path === harness) continue;
        const bytes = sourceOf(path);
        if (!bytes || !current) continue;
        const begin = place(bytes, Number(beginText));
        const end = place(bytes, Math.max(Number(beginText), Number(endText)));
        const where = `${shown(path)}:${begin.line}:${begin.column}`;
        if (kind.startsWith("frame:")) {
            const name = demangle(kind.slice(6));
            current.frames.push({ name, file: shown(path), line: begin.line, column: begin.column });
            // An error with no place of its own (a run past the step limit stops wherever it is) is placed at the function it
            // stopped in, the innermost.
            if (current.file === null) {
                Object.assign(current, { file: shown(path), line: begin.line, column: begin.column, endLine: begin.line,
                    endColumn: begin.column, start: begin.utf16, end: begin.utf16 });
            }
            out.push(`  = note: in \`${name}\`, declared at ${where}`);
        } else if (kind === "site") {
            out.push(`  = note: in the \`#\` site at ${where}`);
        } else if (kind === "related") {
            // A note's own place (the `note:` line just before it): never where the diagnostic itself is.
            out.push(`  --> ${where}`);
        } else if (current.file === null) {
            Object.assign(current, { file: shown(path), line: begin.line, column: begin.column, endLine: end.line, endColumn: end.column,
                start: begin.utf16, end: end.utf16 });
            let lineEnd = begin.lineBegin;
            while (lineEnd < bytes.length && bytes[lineEnd] !== 10) lineEnd++;
            const text = decoder.decode(bytes.subarray(begin.lineBegin, lineEnd)).replace(/\t/g, " ");
            const width = Math.max(1, (end.line === begin.line ? end.column : [...text].length + 1) - begin.column);
            const gutter = " ".repeat(String(begin.line).length);
            out.push(`  --> ${where}`, `${gutter} |`, `${begin.line} | ${text}`, `${gutter} | ${" ".repeat(begin.column - 1)}${"^".repeat(width)}`);
        } else {
            out.push(`  --> ${where}`);
        }
    }
    if (details) out.push(details);
    return { text: out.join("\n"), locations };
}

// Runs a program with the compiler's evaluator: a wrapper module calls the program's `main` at compile time (a `#` site), so the program's
// output is the compiler's, on descriptor 1 and 2, and its result the exit status. Only the clock, random and process.io grants (standard input; no process can start here): no files or
// network. `files` has the program's main.ab; `stdin` is a string or bytes. Returns {status, stdout, stderr, diagnostics}.
// The evaluator's two run-time bounds as a playground user meets them: the compiler's wording names its settings and its own stack.
const stepLimitMessage = /^error\[E_EVAL_STEP_LIMIT\]: compile-time evaluation ran past (\d+) steps.*$/m;
const stackDepthMessage = /^error\[E_EVAL_STACK_DEPTH\]: .*$/m;
const stackDepthText = "error[E_EVAL_STACK_DEPTH]: the program's calls nested deeper than the playground allows (a recursion without end?)";

/** The compiler's diagnostics of a run with the evaluator's bounds in a playground user's words; `stackOverflow`: the engine's own
 *  stack gave out first (compile's result), which adds the same error without a place. */
export function playgroundBounds(diagnostics, stackOverflow = false) {
    const text = diagnostics
        .replace(stepLimitMessage, (_, steps) => `error[E_EVAL_STEP_LIMIT]: the program ran ${steps} steps without finishing (an endless loop?), where the playground stops a run`)
        .replace(stackDepthMessage, stackDepthText);
    return stackOverflow && !stackDepthMessage.test(text) ? `${text}\n${stackDepthText}`.trim() : text;
}

// `onStdout(text)` hears the program's output as it is written; `depthLimit` is the evaluator's nesting bound (evalDepthLimit).
export async function run(module, base, files, { stdin = "", onStdout, depthLimit = evalDepthLimit } = {}) {
    const source = files.get("main.ab");
    const text = typeof source === "string" ? source : new TextDecoder().decode(source);
    const returnsInt = /^fun\s+main\s*(?:\(\s*\))?\s*:\s*(?:int|i64)\b/m.test(text);
    // A program may leave stderr midway through a line.
    const call = returnsInt ? "val result = user.main()\n    eprintln(\"\\nabla-playground-exit=$result\")\n    result" : "user.main()\n    eprintln(\"\\nabla-playground-exit=0\")\n    0";
    const wrapper = `import "abla/io"\nimport "abla/compiler"\n#compilerGrant("clock")\n#compilerGrant("random")\n#compilerGrant("process.io")\nimport "./main.ab" as user\n\nfun evalWrap: int {\n    ${call}\n}\n\nval evalCode = #evalWrap()\n\nfun main: int = 0\n`;
    const all = new Map(files);
    all.set("eval.ab", wrapper);
    all.set("abla.toml", 'compileCapabilities = ["clock", "random", "process.io"]\n');
    const result = await compile(module, base, all, { entry: "eval.ab", stdin: typeof stdin === "string" ? new TextEncoder().encode(stdin) : stdin,
        onStdout, evaluation: true, display: true, evalDepthLimit: depthLimit });
    // The compiler can print timing notes between the wrapper's result and its
    // final reports. Keep those notes and ordinary program stderr.
    const raw = result.stderr.split("\n");
    const report = result.outputTruncated || result.memoryLimit ? -1 : raw.findLastIndex(line => reportLine.test(line));
    const lines = displayLines(result, raw, report);
    const marker = /^abla-playground-exit=(-?\d+)$/;
    const exitAt = lines.findLastIndex((line, index) => index < report && marker.test(line));
    const exit = exitAt < 0 ? null : marker.exec(lines[exitAt]);
    if (report >= 0) {
        const lowered = /^lowered: \d+ functions, \d+ instructions$/.test(lines[report - 1]);
        lines.splice(lowered ? report - 1 : report, lowered ? 2 : 1);
    }
    if (exit !== null) lines.splice(exitAt, 1);
    const located = locateDiagnostics(playgroundBounds(lines.join("\n").trim(), result.stackOverflow), files, base, { harness: "/work/eval.ab" });
    let diagnostics = located.text.trim();
    const ok = result.status === 0 && exit !== null;
    if (result.outputTruncated) diagnostics += `\n\nThe program's output passed ${outputLimitBytes} bytes and the run stopped.`;
    if (result.memoryLimit) diagnostics += `\n\nThe program used more than ${compilerMemoryPages / 16} MiB of memory and the run stopped.`;
    if (!ok && /^error\[E_EVAL_STEP_LIMIT\]/m.test(diagnostics)) {
        diagnostics += "\n\nA longer computation runs with no step limit on your machine: save the source as main.ab and run ablac run main.ab.";
    }
    if (!ok && /^error\[E_EVAL_STACK_DEPTH\]/m.test(diagnostics)) {
        diagnostics += "\n\nA deeper recursion may run on your machine, whose stack is larger: save the source as main.ab and run ablac run main.ab.";
    }
    if (!ok && files.size === 1 && /^error\[E_IMPORT_NOT_FOUND\]: .* \(looked for \/work\/.+\)$/m.test(diagnostics)) {
        diagnostics += "\n\nThis run received only the editor file. If the example has companion files, save them beside main.ab using the paths shown in the example, then run ablac run main.ab locally.";
    }
    return { status: ok ? Number(exit[1]) : 1, stdout: result.stdout, stderr: result.stderr, diagnostics, locations: located.locations, ok,
        memoryBytes: result.memoryBytes };
}

// Compile the opt-in subset. Only the resulting Wasm bytes and bounded
// compiler-phase output cross the worker boundary; the VFS stays behind.
export async function compileGuest(module, base, files) {
    if (!(module?.module instanceof WebAssembly.Module) ||
        !Number.isInteger(module.maximum) || module.maximum > compilerMemoryPages) {
        throw new Error("The playground guest requires a bounded compiler");
    }
    const project = new Map(files);
    for (const path of project.keys()) {
        if (typeof path !== "string" || path.includes("\\") ||
            path.split("/").some(part => part === "" || part === "." || part === "..")) {
            throw new Error("Invalid playground project path");
        }
    }
    project.set("abla.toml", 'compileCapabilities = ["clock", "random", "process.io"]\n');
    const result = await compile(module, base, project, { entry: "main.ab", emitGuest: true, display: true });
    const bytes = result.vfs.read("/.abla-browser-guest.wasm");
    const hasModule = bytes instanceof Uint8Array && bytes.byteLength > 0;
    const ok = result.status === 0 && !result.outputTruncated && hasModule;
    const raw = result.stderr.split("\n");
    const diagnostics = displayLines(result, raw, raw.findLastIndex(line => reportLine.test(line)))
        .filter(line => !/^errors=/.test(line)).join("\n");
    let reason = "";
    if (result.memoryLimit) reason = "The compiler reached its linear memory limit.";
    else if (result.outputTruncated) reason = "The compiler reached its output limit.";
    else if (result.status === 0 && !hasModule) {
        reason = bytes instanceof Uint8Array
            ? "error[E_PLAYGROUND_WASM_MISSING]: The browser compiler wrote an empty WebAssembly module file."
            : "error[E_PLAYGROUND_WASM_MISSING]: The browser compiler reported success but did not write a WebAssembly module.";
    } else if (result.status !== 0 && !/^error\[/m.test(result.stderr)) {
        reason = `error[E_PLAYGROUND_COMPILER_EXIT]: The browser compiler exited with status ${result.status} without reporting a compiler error.`;
    }
    const located = locateDiagnostics([diagnostics, reason].filter(Boolean).join("\n"), project, base, { guest: true });
    return {
        ok,
        status: ok ? 0 : result.status || 1,
        stdout: result.stdout,
        stderr: located.text,
        locations: located.locations,
        stdoutBudget: outputLimitBytes - result.stdoutBytes,
        wasm: ok ? bytes.slice().buffer : null,
    };
}
