// Linux x86-64. Generate one independent oracle per line. A zero exit or
// agreement across modes alone would miss a mistake shared by all modes. The optional checks also need wasmtime.
// node tools/fuzz/everyday.mjs COMPILER NEW_WORK_DIR SEED [--control]
// --control changes one operation in each check, leaving its oracle intact.
// Use a fresh directory for each invocation. For example, after a seed works,
// run that seed again with --control to check that each planted error is
// visible. The partition program returns its checksum as the exit status to
// avoid importing I/O into a test of the size of the LLVM text.
import fs from "node:fs";
import path from "node:path";
import {spawnSync} from "node:child_process";

const [binary, work, start, flag] = process.argv.slice(2);
if (!start || !Number.isSafeInteger(+start) || +start < 1 || +start > 0xffffffff || (flag && flag !== "--control"))
    throw Error("expected COMPILER NEW_WORK_DIR SEED [--control]");
const compiler = path.resolve(binary);
const control = flag === "--control";
const choose = (normal, broken) => control ? broken : normal;
let state = Number(start);
function below(n) {
    state ^= state << 13;
    state ^= state >>> 17;
    state ^= state << 5;
    return (state >>> 0) % n;
}
const pick = xs => xs[below(xs.length)];
const literal = s => JSON.stringify(s).replaceAll("$", "\\$");
const groups = [];
function group(name, declarations, checks) {
    groups.push({name, declarations, checks});
}

const count = 2 + below(9);
const values = Array.from({length: count}, () => 1 + below(1000));
const list = values.reduceRight((tail, x) => `Cell(${x}, ${tail})`, "null");
const head = values[0];
const sum = values.reduce((x, y) => x + y);
const guard = pick(["r == null", "null == r", "!(r != null)"]);
const loop = pick(["while (r != null) {", "while (true) { if (r == null) break"]);
const capacity = pick([0, 1, 3, 4, 5, 8, 31, 32, 257, 1024]);
group("local", `
class Cell(val n: int, val next: Cell? = null)
fun first(): Cell? = ${list}
fun tag(c: Cell?): int = 1
fun tag(c: Cell): int = 2
fun required(c: Cell): int = c.n
fun <T> keep(x: T): T = x
fun total(): int {
    var r = first()
    var sum = 0
    ${loop}
        sum += r.n
        r = ${choose("r.next", "null")}
    }
    sum
}
fun arm(): int {
    var r = first()
    when (r) { null -> 0; else -> ${choose("r.n", "0")} }
}
fun closure(): int {
    var r = first()
    if (${guard}) return 0
    val read = { ${choose("r.n", "0")} }
    read()
}
fun generic(): int {
    var r = first()
    if (${guard}) return 0
    required(keep<Cell>(${choose("r", "Cell(0)")}))
}
fun overload(): int {
    var r = first()
    if (${guard}) return 0
    ${choose("tag(r)", "tag(Cell(0))")}
}
fun snapshot(): int {
    var r = first()
    if (${guard}) return 0
    val saved = r
    r = Cell(0)
    required(${choose("saved", "r")}) + tag(saved)
}
fun growth(): string {
    val xs: array<Cell> = []
    xs.reserve(${capacity})
    for (n in [${values}]) {
        xs.append(Cell(n))
        xs.reserve(xs.size + ${1 + below(6)})
    }
    xs.reserve(0)
    ${choose("", "xs.append(Cell(0))")}
    var sum = 0
    for (x in xs) sum += x.n
    "\${xs.size}:\${sum}:\${xs[0].n}"
}
fun totals(): int {
    val actual = Map<int, int>()
    val reference = Map<int, int>()
    for (n in [0, ${values}, ${values}]) {
        val key = n % 5
        val delta = if (n == 0) 0 else n - 500
        actual.addTo(key, ${choose("delta", "delta + 1")})
        reference.set(key, (reference.get(key) ?? 0) + delta)
        if (actual.size != reference.size || actual.get(key) != reference.get(key)) return -1
    }
    val keys = actual.keys()
    var i = 0
    for (key in reference.keys()) {
        if (keys[i] != key) return -2
        i += 1
    }
    i
}
fun dense(): int {
    val numbers: array<int> = [${head}]
    numbers.reserve(${capacity})
    for (x in [${values}]) numbers.append(x)
    numbers.reserve(numbers.size + 129)
    var result = 0
    for (i in 0 until numbers.size) result += numbers[i] * (i + 1)
    result${choose("", " - numbers[0]")}
}
class Box(var n: int) {
    val saved: array<int> by lazy { [n, n + 1] }
}
fun delayed(): int {
    val box = Box(${head})
    val before = region { box.saved[0] }
    box.n = 0
    before + ${choose("box.saved[1]", "box.n")}
}
`, {
    total: sum, arm: head, closure: head,
    generic: head, overload: 1, snapshot: head + 1,
    growth: `${count}:${sum}:${head}`,
    totals: new Set([0, ...values.map(n => n % 5)]).size,
    dense: values.reduce((total, x, i) => total + x * (i + 2), head),
    delayed: head * 2 + 1
});

const date = new Date(Date.UTC(pick([1900, 1969, 1999, 2000, 2024, 9999]), pick([0,2,11]),
    pick([0,1,2]), pick([0,23]), below(60), below(60), below(1000)));
const local = date.toISOString().slice(0, pick([19,23]));
const suffix = pick(["-00:00","+23:59","-23:59","+01:00","-03:00",
    `${pick(["+","-"])}${String(below(24)).padStart(2,"0")}:${String(below(60)).padStart(2,"0")}`]);
const label = pick(["", "a", "é", "line\nquote\"", "🚀", "\\a", "hello world"]);
const id = pick([-head, 0, head]);
const row = {id, label, values, active: !!below(2)};
const json = JSON.stringify(row);
const shuffled = JSON.stringify({values, extra: [null], label, active:row.active,id});
group("wire", `import "abla/date"
import "abla/json/records"
import "abla/result"
class Packet(val id: int, val label: string, val values: array<int>, val active: bool)
fun offset(): int = utcIso8601Parse("${local}${choose(suffix, "+24:01")}") ?? -1
fun encode(): string = jsonEncodeAs(Packet(${choose(id,id+1)}, ${literal(label)}, [${values}], ${row.active})).unwrap()
fun decode(): string {
    val p = jsonDecodeAs<Packet>(${literal(pick([json,shuffled]))}).unwrap()
    val same = p.label == ${literal(label)}
    var sum = 0
    for (v in p.values) sum += v
    "\${p.id}:\${p.values.size}:\${sum}:\${same}:\${${choose("p.active", "!p.active")}}"
}
`, {offset: Date.parse(local+suffix), encode:json, decode:`${id}:${count}:${sum}:true:${row.active}`});

group("target", `import "abla/simd/target"
noescape extern:"c" fun absentOnHost(): int
fun target(): int {
    if (${pick(["simdTargetArch()", "#simdTargetArch()"])} == ${choose("SIMD_ARCH_X86_64","SIMD_ARCH_AARCH64")}) return ${head}
    0
}
`, {target:head});

// Straddle the text-size cutoff. Check the decision against the actual IR
// size, since both LLVM and the hosted runtime change that size over time.
const n = [66, 505, 393, 457][Number(start) % 4] + below(65);
const parts = Array.from({length:n}, () => 1 + below(30));
group("partition", `${parts.map((v,i)=>`fun part${i}: int = ${i ? v : choose(v,v+1)}`).join("\n")}
fun dispatch(i: int): () -> int = when (i) {
${parts.slice(0,-1).map((_,i)=>`    ${i} -> part${i}`).join("\n")}
    else -> part${n-1}
}
fun partition(): int {
    var sum = 0
    for (i in 0 until ${n}) sum += dispatch(i)()
    1 + sum % 99
}
`, {partition:1+parts.reduce((x,y)=>x+y)%99});

// Each seed uses every source on both sides. Eight consecutive seeds cover
// every ordered pair for each type. Keep a direct comparison at each site:
// passing both operands to a common helper would hide their representations.
const optionalTypes = [
    ["int", "17", "-8"], ["bool", "true", "false"],
    ["f32", "f32(0.5)", "f32(-1.25)"], ["f64", "0.5", "-1.25"],
    ["string", '"oak"', '"elm"'], ["Tint", "Tint.Red", "Tint.Blue"],
    ["Item", "Item(4)", "Item(4)"] // equal fields, distinct identities
];
let optional = `
enum Tint { Red, Blue }
class Item(val id: int)
fun <T> relay(value: T?): T? = value
`;
const equality = {};
const equalitySites = {};
for (const [i, [type, one, two]] of optionalTypes.entries()) {
    // Three bits per source. OR the five scenarios so every comparison
    // executes even if an earlier one disagreed with the oracle.
    const t = type + "?";
    const source = side => [`box.${side}`, `local${side}`, side, `call${i}(${side})`,
        `items[${side === "a" ? 0 : 1}]`, `m.get(${side === "a" ? 0 : 1})`,
        `relay<${type}>(${side})`, `erased${side}`];
    const left = source("a"), right = source("b");
    const name = "optional" + type;
    const sites = equalitySites[name] = [];
    const checks = left.map((x, j) => {
        const y = right[(j + Number(start)) % right.length];
        // An any pattern isn't legal on a typed subject. Put the erased
        // value first in that when, keeping both other comparisons ordered.
        const [subject, pattern] = y === "erasedb" ? [y,x] : [x,y];
        sites.push(`${x} == ${y}`, `${x} != ${y}`, `when (${subject}) { ${pattern} -> … }`);
        return `    if ((${x} ${choose("==","!=")} ${y}) != same) failures += ${1 << (3*j)}
    if ((${x} ${choose("!=","==")} ${y}) == same) failures += ${2 << (3*j)}
    if ((when (${subject}) { ${pattern} -> true; else -> false }) ${choose("!=","==")} same) failures += ${4 << (3*j)}`;
    });
    optional += `
class Pair${i}(val a: ${t}, val b: ${t})
fun call${i}(x: ${t}): ${t} = x
fun compare${i}(a: ${t}, b: ${t}, same: bool): int {
    val box = Pair${i}(a, b)
    val locala = a
    val localb = b
    val items: array<${t}> = [a, b]
    val m: Map<int, ${t}> = Map()
    m.set(0, a)
    m.set(1, b)
    val eraseda: any = a
    val erasedb: any = b
    var failures = 0
${checks.join("\n")}
    failures
}
fun ${name}(): int {
    val x: ${type} = ${one}
    val y: ${type} = ${two}
    return compare${i}(x, x, true) | compare${i}(x, y, false) |
        compare${i}(null, x, false) | compare${i}(x, null, false) |
        compare${i}(null, null, true)
}
`;
    equality[name] = 0;
}
group("optional", optional, equality);

// Literal null and ?? take different lowering paths from comparing two
// optionals. In particular keep xs.last() directly on the left of ??.
let reads = `
import "abla/array"

class Token(val id: int)
`;
const readChecks = {};
for (const [type, value, fallback] of [
    ["int", String(head), "-1"], ["f64", head + ".25", "1.5"],
    ["bool", "false", "true"], ["string", literal("item" + head), '""'],
    ["Token", `Token(${head})`, `Token(${head})`]
]) {
    const name = "read" + type;
    const sites = equalitySites[name] = [];
    const checks = [];
    const check = (test, expected) => {
        checks.push(`    if ((${test}) ${choose("!=", "==")} ${expected}) failures += ${2 ** sites.length}`);
        sites.push(test);
    };
    for (const x of ["xs.last()", "xs.first()", "items[0]", "pops.removeLastOrNull()",
                     "m.get(1)", "box.value", `given${type}(lent)`, "lent"]) {
        check(`${x} ?? ${type === "Token" ? "other" : fallback}`, "expected");
        check(`${x} == null`, "absent");
        check(`null == ${x}`, "absent");
        check(`${x} != null`, "present");
        check(`null != ${x}`, "present");
    }
    reads += `
class Box${type}(val value: ${type}?)
fun given${type}(x: ${type}?): ${type}? = x
fun probe${type}(lent: ${type}?, value: ${type}, other: ${type}, present: bool): int {
    val absent = !present
    val expected = if (present) value else other
    val box = Box${type}(lent)
    val items: array<${type}?> = [lent]
    val xs: array<${type}> = []
    val pops: array<${type}> = []
    val m = Map<int, ${type}>()
    if (present) {
        xs.append(value)
        // Each of the five checks consumes a separate copy.
        for (i in 0 until 5) pops.append(value)
        m.set(1, value)
    }
    var failures = 0
${checks.join("\n")}
    failures
}
fun ${name}(): int {
    val value = ${value}
    val other = ${fallback}
    probe${type}(value, value, other, true) | probe${type}(null, value, other, false)
}
`;
    readChecks[name] = 0;
}
group("reads", reads, readChecks);

fs.mkdirSync(work);
process.chdir(work);
let failed = false;
for (const {name, declarations, checks} of groups) {
    const byExit = name === "partition";
    const dir = path.resolve(name);
    fs.mkdirSync(dir);
    const names = Object.keys(checks);
    const expected = byExit ? "" : Object.values(checks).join("\n")+"\n";
    fs.writeFileSync(path.join(dir,"expected"),byExit ? "exit " + checks.partition : expected);
    const modes = ["interp","jit","run","fast","release"];
    if (name === "optional" || name === "reads") modes.push("run-fast", "wasm");
    for (const mode of modes) {
        const ct = mode === "interp" || mode === "jit" ? "#" : "";
        // Keep the absent symbol outside #. Compile-time effect checking
        // rejects an extern even in an unreachable arm.
        const linkProbe = name === "target" ?
            "    if (simdTargetArch() == SIMD_ARCH_AARCH64) println(absentOnHost())\n" : "";
        const main = byExit ? `fun main: int = ${ct}partition()` :
            `fun main {\n${linkProbe}${names.map(k=>`    println(${ct}${k}())`).join("\n")}\n}`;
        const file = ct ? "ct.ab" : "app.ab";
        fs.writeFileSync(path.join(dir,file),(byExit ? "" : 'import "abla/io"\n')+declarations+"\n"+main+"\n");
        // Even identical target checks must execute again in both evaluators.
        const env = {...process.env, ABLA_CACHE_DIR:path.join(dir,"cache")};
        delete env.ABLA_COMPILE_EVAL;
        delete env.ABLA_KEEP_LLVM_TEXT;
        if (ct) env.ABLA_COMPILE_EVAL = mode;
        if (mode === "jit") {
            env.ABLA_COMPILE_EVAL_TRACE = "1";
            env.ABLA_COMPILE_EVAL_TRIAL_STEPS = "0";
        }
        if (byExit && mode === "fast") {
            env.ABLA_KEEP_LLVM_TEXT = "1";
            env.ABLA_DEBUG = "0";
            env.ABLA_CACHE_DIR = path.join(dir,"parts");
        }
        const invoke = (exe,args) => {
            const result = spawnSync(exe,args,{cwd:dir,env,timeout:60000,killSignal:"SIGKILL"});
            fs.appendFileSync(path.join(dir,mode+".log"),result.stderr ?? "");
            if (result.error || result.signal || (result.status >= 128 && result.status <= 159)) {
                console.error("STOP", start, name, mode, exe, ...args, result.signal, result.status, result.error?.code);
                process.exit(2);
            }
            return result;
        };
        let r;
        if (mode === "run") r = invoke(compiler,["run",file]);
        else if (mode === "run-fast") r = invoke(compiler,["run","--fast",file]);
        else {
            const flags = mode === "wasm" ? ["--target","wasm32-wasi"] : mode === "release" ? [] : ["--fast"];
            if (!byExit || mode !== "fast") flags.push("--no-cache");
            r = invoke(compiler, ["build", ...flags, file, "-o", mode]);
            if (r.status !== 0) {
                console.error("BUILD",start,name,mode,r.status);
                failed = true;
                continue;
            }
            if (mode === "jit") {
                const native = r.stderr.toString().split("\n").filter(x => x.startsWith("note[ct-jit]: native at ct.ab:"));
                if (native.length !== names.length + Number(declarations.includes("#simdTargetArch()"))) {
                    console.error("JIT", start, name, native.length);
                    failed = true;
                }
            }
            if (byExit && mode === "fast") {
                const size = fs.statSync(path.join(dir,mode+".ll")).size;
                const num = fs.readdirSync(env.ABLA_CACHE_DIR).filter(x=>/^native-partition-.*\.o$/.test(x)).length;
                console.log("PARTS",start,size,num);
                if (size <= 2097152 || (size <= 3145728 ? num < 3 : num !== 0)) {
                    console.error("PARTITION", start, size, num);
                    failed = true;
                }
            }
            r = mode === "wasm" ? invoke("wasmtime",[mode]) : invoke("./"+mode,[]);
        }
        fs.writeFileSync(path.join(dir,mode+".out"),r.stdout);
        const lines = r.stdout.toString().split("\n");
        const mismatches = byExit ? +(r.status !== checks.partition) :
            Object.values(checks).filter((v,i)=>String(v)!==lines[i]).length;
        const planted = byExit ? r.status === 1 + checks.partition % 99 && !r.stdout.length :
            r.status === 0 && mismatches === names.length && lines.length === names.length + 1 && lines.at(-1) === "";
        const matches = r.status === (byExit ? checks.partition : 0) && r.stdout.equals(Buffer.from(expected));
        if (!(control ? planted : matches)) {
            if (name === "optional" || name === "reads") names.forEach((key, i) => {
                // Eight sources with five checks each need more than JS's 32-bit bitwise operators.
                if (!/^\d+$/.test(lines[i])) return;
                const mask = BigInt(lines[i]);
                const sites = equalitySites[key].filter((_, bit) => mask & (1n << BigInt(bit)));
                if (sites.length) console.error("COMPARISON", start, mode, key, sites.join(", "));
            });
            console.error("DIFF",start,name,mode,r.status,JSON.stringify(r.stdout.toString()),"want",JSON.stringify(checks));
            failed = true;
        } else {
            console.log(control ? "CAUGHT" : "OK", start, name, mode, names.join(","));
        }
    }
}
if (failed) process.exitCode = 1;
