// $regex literals (checked and compiled when the program is built, with their typed named captures) against the run-time regexCompile on the same random patterns as differential.mjs.
//
//   literal.mjs COMPILER RUN_PROGRAM [PATTERNS=1500] [SEED=1] [CHUNK=150]    RUN_PROGRAM is the program of tools/regex-node/run.ab, built
//
// A pattern regexCompile takes goes into a generated program as $regex("...") (for a named group, with its typed fields too); one it refuses goes into another that must not build,
// with the same offset and message at each literal. The generated program compares, for each pattern and two texts, what the literal and the compiled Regex give (find, findAll, matchFull,
// replace, matches, matchPrefixEnd, findStart, find at four starts) and, for named groups, each typed field against the numbered group; and it prints that string also computed at
// compile time (#) so the three modes of ABLA_COMPILE_EVAL (interp, jit, auto) are compared with run time. Any difference is a FINDING.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { makeCases } from "./gen.mjs";

const [compiler, runProgram] = process.argv.slice(2, 4);
const count = Number(process.argv[4] ?? 1500), seedValue = process.argv[5] ?? 1, chunkSize = Number(process.argv[6] ?? 150);
const modes = (process.env.REGEX_LITERAL_MODES ?? "interp jit auto").split(" ");
const dir = fs.mkdtempSync(path.join(process.env.REGEX_NODE_TMP ?? os.tmpdir(), "regex-literal-"));
const hex = (s) => Buffer.from(s).toString("hex");
const esc = (s) => '"' + [...s].map((c) => c === "\\" ? "\\\\" : c === '"' ? '\\"' : c === "$" ? "\\$" : c === "\n" ? "\\n" : c === "\t" ? "\\t" : c).join("") + '"';
const findings = []; const tally = { patterns: count, accepted: 0, refused: 0, named: 0, refusalsChecked: 0, chunks: 0, runs: 0 };
const cases = makeCases(count, seedValue);
const unique = [...new Map(cases.filter((c) => c.p.length > 0).map((c) => [c.p, c])).values()]; // an empty pattern is an empty line for the run program
// which patterns regexCompile takes, and the error of those it refuses
fs.writeFileSync(path.join(dir, "patterns.txt"), unique.map((c) => hex(c.p)).join("\n") + "\n");
const verdicts = spawnSync(runProgram, ["errors", path.join(dir, "patterns.txt")], { encoding: "utf8", maxBuffer: 1 << 28 }).stdout.split("\n").filter((l) => l.length);
if (verdicts.length !== unique.length) { console.log(`FINDING [harness] ${verdicts.length} verdicts for ${unique.length} patterns`); process.exit(2); }
const accepted = [], refused = [];
unique.forEach((c, i) => (verdicts[i] === "OK" ? accepted.push(c) : refused.push({ ...c, error: verdicts[i] })));
tally.accepted = accepted.length; tally.refused = refused.length;
// the numbered index of each named group: the order of the opening parentheses
function namedGroups(p) {
  const out = []; let n = 0, inClass = false;
  for (let i = 0; i < p.length; i++) {
    const c = p[i];
    if (c === "\\") { i++; continue; }
    if (inClass) { if (c === "]") inClass = false; continue; }
    if (c === "[") { inClass = true; if (p[i + 1] === "^") i++; if (p[i + 1] === "]") i++; continue; }
    if (c !== "(") continue;
    if (p[i + 1] !== "?") { n++; continue; }
    const m = /^\(\?<([A-Za-z_][A-Za-z0-9_]*)>/.exec(p.slice(i)); if (m) { n++; out.push({ name: m[1], index: n }); }
  }
  return { out, total: n };
}
const header = `import "abla/io"
import "abla/text"
import "abla/regex"

fun spans(m: RegexMatch?, groups: int): string {
    if (m == null) return "none"
    var out = "\${m.groupStart(0)},\${m.groupEnd(0)}"
    for (i in 1 until groups + 1) out = out + ";\${m.groupStart(i)},\${m.groupEnd(i)}"
    out
}

fun lineOf(re: Regex, text: string): string {
    var out = spans(re.find(text), re.groupCount)
    for (m in re.findAll(text)) out = out + " all \${m.start()},\${m.end()}"
    out = out + " full " + spans(re.matchFull(text), re.groupCount) + " replace " + re.replace(text, "[$0]")
    out = out + " matches \${re.matches(text)} prefix \${re.matchPrefixEnd(text)}"
    for (k in -1..3) out = out + " at\${k} \${re.findStart(text, k)} \${spans(re.find(text, k), re.groupCount)}"
    out
}
`;
function chunkProgram(list) {
  let s = header;
  s += `val patterns: array<string> = [${list.map((c) => esc(c.p)).join(", ")}]\n`;
  s += `val texts: array<string> = [${list.map((c) => c.texts.slice(0, 2).map(esc).join(", ")).join(", ")}]\n`;
  const named = [];
  s += "fun literals(): array<Regex> = [\n" + list.map((c, i) => { const g = namedGroups(c.p); if (g.out.length) { named.push({ i, c, g }); return `    $regex(${esc(c.p)}).regex`; } return `    $regex(${esc(c.p)})`; }).join(",\n") + "\n]\n";
  // typed accessors for find, findAll and matchFull, and the same read from the numbered groups
  let typedFns = "", numberedFns = "";
  for (const { i, c, g } of named) {
    const typedOne = (v) => `${g.out.map((x) => `val t${x.index}: string? = ${v}.${x.name}`).join("\n        ")}\n        out = out + "|" + ${g.out.map((x) => `(t${x.index} ?? "<none>")`).join(` + ";" + `)}`;
    typedFns += `fun typed${i}(text: string): string {
    val n = $regex(${esc(c.p)})
    var out = ""
    val f = n.find(text)
    if (f == null) out = out + "find none" else {
        ${typedOne("f")}
    }
    for (m in n.findAll(text)) {
        ${typedOne("m")}
    }
    val w = n.matchFull(text)
    if (w == null) out = out + " full none" else {
        ${typedOne("w")}
    }
    out + " matches \${n.matches(text)} replace " + n.replace(text, "[$0]")
}
`;
    const numberedOne = (v) => `out = out + "|" + ${g.out.map((x) => `(${v}.group(${x.index}) ?? "<none>")`).join(` + ";" + `)}`;
    numberedFns += `fun numbered${i}(text: string): string {
    val re = regexCompile(patterns[${i}]).regex
    var out = ""
    val f = re.find(text)
    if (f == null) out = out + "find none" else {
        ${numberedOne("f")}
    }
    for (m in re.findAll(text)) {
        ${numberedOne("m")}
    }
    val w = re.matchFull(text)
    if (w == null) out = out + " full none" else {
        ${numberedOne("w")}
    }
    out + " matches \${re.matches(text)} replace " + re.replace(text, "[$0]")
}
`;
  }
  s += typedFns + numberedFns;
  s += `fun literalLines(): string {
    val lits = literals()
    var out = ""
    for (i in 0 until lits.size) {
        for (k in 0 until 2) out = out + lineOf(lits[i], texts[i * 2 + k]) + "\\n"
    }
    out
}

fun runtimeLines(): string {
    var out = ""
    for (i in 0 until patterns.size) {
        val re = regexCompile(patterns[i]).regex
        for (k in 0 until 2) out = out + lineOf(re, texts[i * 2 + k]) + "\\n"
    }
    out
}

fun typedLines(): string {
    var out = ""
${named.map(({ i }) => `    for (k in 0 until 2) out = out + "\${typed${i}(texts[${i} * 2 + k])}\\n"`).join("\n")}
    out
}

fun numberedLines(): string {
    var out = ""
${named.map(({ i }) => `    for (k in 0 until 2) out = out + "\${numbered${i}(texts[${i} * 2 + k])}\\n"`).join("\n")}
    out
}

fun differences(label: string, expected: string, actual: string): int {
    val a = expected.split("\\n")
    val b = actual.split("\\n")
    var bad = 0
    if (a.size != b.size) { println("DIFF \$label: \${a.size} lines against \${b.size}"); bad = 1 }
    for (i in 0 until (if (a.size < b.size) a.size else b.size)) {
        if (a[i] != b[i]) {
            bad = bad + 1
            if (bad <= 5) println("DIFF \$label line \$i pattern \${patterns[i / 2]}: expected \${a[i]} | got \${b[i]}")
        }
    }
    bad
}

fun main: int {
    val runtime = runtimeLines()
    var bad = differences("literal against regexCompile", runtime, literalLines())
    bad = bad + differences("typed named captures against numbered groups", numberedLines(), typedLines())
    val atCompileTime = #(literalLines())
    bad = bad + differences("compile time against run time", runtime, atCompileTime)
    val typedAtCompileTime = #(typedLines())
    bad = bad + differences("typed named captures at compile time against run time", numberedLines(), typedAtCompileTime)
    println("literal-chunk patterns \${patterns.size} named ${named.length} differences \$bad")
    if (bad == 0) 0 else 1
}
`;
  return { source: s, named: named.length };
}
const sizes = [];
// a module takes 64 generated named-capture namespaces (E_EXT_NAMESPACE_LIMIT); a named pattern is two sites here, so a chunk ends at 30 named patterns
const chunks = []; { let cur = [], named = 0; for (const c of accepted) { const isNamed = namedGroups(c.p).out.length > 0; if (cur.length >= chunkSize || (isNamed && named >= 30)) { chunks.push(cur); cur = []; named = 0; } cur.push(c); if (isNamed) named++; } if (cur.length) chunks.push(cur); }
for (const [c, list] of chunks.entries()) { const { source, named } = chunkProgram(list); tally.named += named; tally.chunks++;
  for (const mode of modes) {
    const base = path.join(dir, `chunk${c}-${mode}`); fs.writeFileSync(base + ".ab", source);
    const t0 = Date.now();
    const build = spawnSync(compiler, ["build", base + ".ab", "-o", base + ".bin", "--no-cache"], { encoding: "utf8", env: { ...process.env, ABLA_COMPILE_EVAL: mode, ABLA_NO_SIDECAR: "1" }, timeout: 900000, maxBuffer: 1 << 28, stdio: ["ignore", "pipe", "pipe"] });
    sizes.push(`${mode} chunk ${c}: build ${((Date.now() - t0) / 1000).toFixed(1)} s`);
    if (build.status !== 0) { findings.push(`FINDING [build] chunk ${c} mode ${mode}: ${(build.stderr + build.stdout).slice(0, 900)}`); continue; }
    const run = spawnSync(base + ".bin", [], { encoding: "utf8", timeout: 600000, maxBuffer: 1 << 28 }); tally.runs++;
    const text = run.stdout.trim();
    if (run.status !== 0 || !/differences 0$/.test(text)) findings.push(`FINDING [literal] chunk ${c} mode ${mode} (exit ${run.status}): ${text.slice(0, 1500)} ${run.stderr.slice(0, 300)}`);
    if (process.env.REGEX_LITERAL_KEEP !== "1") { fs.rmSync(base + ".bin", { force: true }); }
  }
}
// the patterns regexCompile refuses must not build as literals, with the same offset and message at every one
if (refused.length) {
  const picked = refused;
  let s = 'import "abla/io"\nimport "abla/regex"\n' + picked.map((c, i) => `fun r${i}(): Regex = $regex(${esc(c.p)})`).join("\n") + "\nfun main { println(\"built\") }\n";
  const file = path.join(dir, "refused.ab"); fs.writeFileSync(file, s);
  const build = spawnSync(compiler, ["build", file, "-o", file + ".bin", "--no-cache"], { encoding: "utf8", env: { ...process.env, ABLA_COMPILE_EVAL: "interp", ABLA_NO_SIDECAR: "1" }, timeout: 900000, maxBuffer: 1 << 28, stdio: ["ignore", "pipe", "pipe"] });
  const output = build.stderr + build.stdout;
  if (build.status === 0) findings.push("FINDING [refusal] a program with every refused pattern as a $regex literal built");
  const got = [...output.matchAll(/invalid \$regex at pattern byte (\d+): ([^\n]*)/g)].map((m) => `E ${m[1]} ${m[2].trim()}`);
  const expected = picked.map((c) => c.error);
  tally.refusalsChecked = got.length;
  const remaining = [...got];
  let missing = 0; const missingExamples = [];
  for (const [i, e] of expected.entries()) { const at = remaining.indexOf(e); if (at >= 0) remaining.splice(at, 1); else { missing++; if (missingExamples.length < 5) missingExamples.push(`${JSON.stringify(picked[i].p)} runtime "${e}"`); } }
  if (missing || remaining.length) findings.push(`FINDING [refusal] ${expected.length} patterns refused at run time, ${got.length} $regex errors; ${missing} without the same offset and message at a literal, ${remaining.length} errors without a pattern: ${missingExamples.join("; ")} ${remaining.slice(0, 3).join("; ")}`);
}
console.log(JSON.stringify(tally));
console.log(sizes.slice(0, 6).join("; "));
for (const f of findings.slice(0, 20)) console.log(f);
console.log(`regex-literal: ${tally.accepted} accepted patterns as literals in ${tally.chunks} chunks x ${modes.length} modes, ${tally.refused} refused, ${findings.length} FINDING`);
fs.rmSync(dir, { recursive: true, force: true });
process.exit(findings.length ? 1 : 0);
