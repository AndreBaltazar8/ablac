// Hostile text for the embedded subparsers ($json, $jsons, $jsonw, $regex, $sql, $xml, $xmlw, $html): the uses of them in tests/cases and
// stdlib/, each run mutating the text of one use only (inside its braces, its string or its markup) and leaving the Abla around it as it
// was, fed to `--emit-llvm` under the same time and address-space limit and judged as tools/source-fuzz/fuzz.mjs judges: a crash, a hang, a
// failed compile with no error line, an error line with no source position, or an internal error. Usage:
//   node tools/source-fuzz/subparser.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]
// Each finding's source is kept in OUTDIR/<kind>-<n>.ab, with the seed, index, file, subparser and mutations in OUTDIR/findings.txt; mutant N
// of seed S is made from the stream of S and N alone (FUZZ_FIRST=N, COUNT 1 repeats it).
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const [compiler, seedText, countText, outDir, secondsText = "30", gigabytesText = "8"] = process.argv.slice(2);
if (!compiler || !seedText || !countText || !outDir) { console.error("usage: subparser.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]"); process.exit(2); }
const seed = Number(seedText), count = Number(countText), seconds = Number(secondsText), gigabytes = Number(gigabytesText);
fs.mkdirSync(outDir, { recursive: true });
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");

// mulberry32: the whole stream is a function of (seed, index).
function stream(a) { return () => { a |= 0; a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

// Where a use's text is: `$json {…}` (and jsons, `$jsonw(target) {…}`) the balanced braces; `$regex("…")` and `$sql("…")` the string
// (or a raw `"""…"""`); `$html <…>` and `$xml <…>` (`$xmlw(target) <…>`) the markup up to the end of its line.
const useRe = /\$(jsonw|jsons|json|regex|sql|xmlw|xml|html)\b/g;
function skipString(text, i) { // text[i] is `"`: the index after the string (or after a raw `"""…"""`)
  if (text.startsWith('"""', i)) { const end = text.indexOf('"""', i + 3); return end < 0 ? -1 : end + 3; }
  for (let j = i + 1; j < text.length; j++) { if (text[j] === "\\") j++; else if (text[j] === '"') return j + 1; else if (text[j] === "\n") return -1; }
  return -1;
}
function skipBalanced(text, i, open, close) { // text[i] is `open`: the index after its `close`
  let depth = 0;
  for (let j = i; j < text.length; j++) {
    const c = text[j];
    if (c === '"') { const e = skipString(text, j); if (e < 0) return -1; j = e - 1; continue; }
    if (c === open) depth++;
    else if (c === close && --depth === 0) return j + 1;
  }
  return -1;
}
function spans(text) {
  const found = [];
  for (const m of text.matchAll(useRe)) {
    const lineStart = text.lastIndexOf("\n", m.index) + 1;
    if (text.slice(lineStart, m.index).includes("//")) continue; // in a comment (or after one on its line)
    const quotes = (text.slice(lineStart, m.index).match(/"/g) ?? []).length;
    if (quotes % 2 === 1) continue; // inside a string: an interpolation's name, not a use
    const name = m[1];
    let i = m.index + m[0].length;
    if ((name === "jsonw" || name === "xmlw") && text[i] === "(") { i = skipBalanced(text, i, "(", ")"); if (i < 0) continue; }
    while (text[i] === " " || text[i] === "\t") i++;
    if (name.startsWith("json")) {
      if (text[i] !== "{") continue;
      const end = skipBalanced(text, i, "{", "}");
      if (end > i) found.push({ name, begin: i, end });
    } else if (name === "regex" || name === "sql") {
      if (text[i] !== "(") continue;
      let j = i + 1; while (text[j] === " ") j++;
      if (text[j] !== '"') continue;
      const end = skipString(text, j);
      if (end > j) found.push({ name, begin: j, end });
    } else {
      if (text[i] !== "<") continue;
      let end = text.indexOf("\n", i); if (end < 0) end = text.length;
      found.push({ name, begin: i, end });
    }
  }
  return found;
}

const sources = [];
(function walk(dir) { for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const p = path.join(dir, e.name); if (e.isDirectory()) walk(p); else if (e.name.endsWith(".ab")) { const s = fs.statSync(p).size; if (s > 0 && s < 400000) { const text = fs.readFileSync(p, "utf8"); if (spans(text).length > 0) sources.push(p); } } } })(path.join(root, "tests/cases"));
(function walk(dir) { for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const p = path.join(dir, e.name); if (e.isDirectory()) walk(p); else if (e.name.endsWith(".ab")) { const s = fs.statSync(p).size; if (s > 0 && s < 400000) { const text = fs.readFileSync(p, "utf8"); if (spans(text).length > 0) sources.push(p); } } } })(path.join(root, "stdlib"));
sources.sort();
if (process.env.FUZZ_SKIP) { const skip = new RegExp(process.env.FUZZ_SKIP); for (let i = sources.length - 1; i >= 0; i--) if (skip.test(sources[i])) sources.splice(i, 1); }
if (process.env.FUZZ_LIST) { for (const s of sources) console.log(path.relative(root, s), spans(fs.readFileSync(s, "utf8")).map((u) => u.name).join(",")); process.exit(0); }

// Pieces of each language, and its brackets to nest.
const pools = {
  json: ["{", "}", "[", "]", ":", ",", '"', '\\"', "\\u", "\\uD800", "\\u0000", "1e999", "-0", "1.", ".5", "01", "tru", "nul", "true", "null", "NaN", "Infinity", "-", "+1", "9".repeat(400), "${", "{x}", "key", "/*", "//", "\u0000", "\x7f", "é", "😀", "\n", ",,", "}}", "]]"],
  regex: ["(", ")", "[", "]", "{", "}", "*", "+", "?", "|", "^", "$", "\\", "\\d", "\\p{", "\\k<", "(?<", "(?<n>", "(?:", "(?=", "(?!", "(?<=", "{999999999}", "{2,1}", "{,", "[z-a]", "[^]", "\\u{110000}", "\\x", "\\1", "\\99", "**", "+?", "${", "\"", "\u0000", "é", "😀", "\n"],
  sql: ["'", "''", '\\"', ";", "--", "/*", "*/", "${", "${x}", "::", "::integer", "?", "$1", "(", ")", ",", "SELECT", "FROM", "WHERE", "E'", "\\", "\u0000", "é", "\n", "1e999", "9".repeat(400)],
  xml: ["<", ">", "</", "/>", "=", '"', "'", "&", "&amp;", "&#x110000;", "&#0;", "&lt", "&unknown;", "<!--", "-->", "<![CDATA[", "]]>", "<?", "?>", "<!DOCTYPE", "{", "}", "{x}", "{{", "}}", "xmlns=", "xmlns:p=", "p:", ":", "\u0000", "é", "😀", "\n", "\"\""],
};
const poolFor = (name) => name.startsWith("json") ? pools.json : (name === "regex" ? pools.regex : (name === "sql" ? pools.sql : pools.xml));
const nestFor = (name) => name.startsWith("json") ? ["[", "{\"a\":"] : (name === "regex" ? ["(", "(?:", "["] : (name === "sql" ? ["(", "${"] : ["<a>", "<a b=\"", "{"]));

const mutate = (rand, text, use, label) => {
  const pick = (n) => Math.floor(rand() * n);
  const pool = poolFor(use.name);
  // A string-delimited use keeps its quotes: the mutation is inside them.
  const quoted = use.name === "regex" || use.name === "sql";
  const raw = quoted && text.startsWith('"""', use.begin);
  const innerBegin = use.begin + (quoted ? (raw ? 3 : 1) : 0), innerEnd = use.end - (quoted ? (raw ? 3 : 1) : 0);
  let s = text.slice(innerBegin, innerEnd);
  const n = 1 + pick(3);
  for (let k = 0; k < n; k++) {
    const at = pick(s.length + 1);
    switch (pick(12)) {
      case 0: s = s.slice(0, at) + s.slice(at + 1 + pick(8)); label.push("delete"); break;
      case 1: s = s.slice(0, at) + pool[pick(pool.length)] + s.slice(at); label.push("insert-pool"); break;
      case 2: { const t = pool[pick(pool.length)]; s = s.slice(0, at) + t + s.slice(at + t.length); label.push("replace-pool"); break; }
      case 3: { const i = pick(s.length + 1), j = Math.min(s.length, i + 1 + pick(60)); s = s.slice(0, at) + s.slice(i, j) + s.slice(at); label.push("duplicate-range"); break; }
      case 4: { const o = nestFor(use.name)[pick(nestFor(use.name).length)]; s = s.slice(0, at) + o.repeat(50 + pick(20000)) + s.slice(at); label.push("deep-open"); break; }
      case 5: { const i = pick(s.length + 1), j = Math.min(s.length, i + 1 + pick(40)); s = s.slice(0, at) + s.slice(i, j).repeat(100 + pick(20000)) + s.slice(at); label.push("repeat-range"); break; }
      case 6: s = s.slice(0, at) + "x".repeat(1 + pick(1000000)) + s.slice(at); label.push("long-run"); break;
      case 7: s = s.slice(0, at) + "9".repeat(10 + pick(100000)) + s.slice(at); label.push("long-number"); break;
      case 8: s = s.slice(0, at); label.push("truncate"); break;
      case 9: s = s.slice(0, at) + ["\u0000", "�", "\r", "\r\n", "\t", "\x7f", "\x1b", "﻿", " ", "\\"][pick(10)] + s.slice(at); label.push("odd-char"); break;
      case 10: { const i = pick(s.length), j = pick(s.length); if (i < s.length && j < s.length) { const a = s.split(""); [a[i], a[j]] = [a[j], a[i]]; s = a.join(""); } label.push("swap-chars"); break; }
      case 11: s = s.slice(0, at) + pool[pick(pool.length)].repeat(100 + pick(5000)) + s.slice(at); label.push("repeat-pool"); break;
    }
  }
  return text.slice(0, innerBegin) + s + text.slice(innerEnd);
};

const limit = (command, args) => ["prlimit", [`--as=${gigabytes * 1073741824}`, "--", command, ...args]];
const findings = []; const seen = new Set(); const tally = { runs: 0, ok: 0, refused: 0 };
const noteFinding = (kind, key, detail, file, source, labels, index) => {
  tally[kind] = (tally[kind] ?? 0) + 1; if (seen.has(kind + ":" + key)) return; seen.add(kind + ":" + key);
  const n = findings.length; const out = path.join(outDir, `${kind}-${n}.ab`); fs.writeFileSync(out, source);
  const line = `${kind} seed ${seed} index ${index} file ${path.relative(root, file)} mutations ${labels.join(",")} size ${source.length}: ${detail}\n  kept ${out}`;
  findings.push(line); fs.appendFileSync(path.join(outDir, "findings.txt"), line + "\n");
};
const first = Number(process.env.FUZZ_FIRST ?? 0);
for (let index = first; index < first + count; index++) {
  const rand = stream((seed * 1000003 + index) | 0);
  const file = sources[Math.floor(rand() * sources.length)];
  const text = fs.readFileSync(file, "utf8");
  const uses = spans(text); const use = uses[Math.floor(rand() * uses.length)];
  const labels = [use.name]; let source = mutate(rand, text, use, labels);
  // A module with no `fun main` (stdlib's, a test's imported module) gets one, so it is checked whole and not refused for E_NO_MAIN.
  if (!/\bfun main\b/.test(source)) source += "\nfun main: int = 0\n";
  // (A use under stdlib/ is compiled where it is, so its relative imports resolve: the mutant replaces a copy beside it.)
  const work = path.join(path.dirname(file), `.subparser-fuzz-${process.pid}.ab`); fs.writeFileSync(work, source);
  const [cmd, args] = limit(compiler, ["--emit-llvm", work]);
  const r = spawnSync(cmd, args, { timeout: seconds * 1000, killSignal: "SIGKILL", stdio: ["ignore", "ignore", "pipe"], maxBuffer: 1 << 28, env: { ...process.env, ABLA_DEBUG: "0" } });
  fs.rmSync(work, { force: true });
  tally.runs++;
  const stderr = (r.stderr ?? Buffer.alloc(0)).toString("latin1");
  if (r.error && r.error.code === "ETIMEDOUT") { noteFinding("hang", labels.join(","), `no answer in ${seconds} s`, file, source, labels, index); continue; }
  if (r.signal) { noteFinding("crash", `${r.signal}:${labels.join(",")}`, `signal ${r.signal}; ${stderr.split("\n").slice(-3).join(" | ").slice(0, 200)}`, file, source, labels, index); continue; }
  if (r.status === 0) { tally.ok++; continue; }
  tally.refused++;
  const lines = stderr.split("\n"); const errors = []; for (let i = 0; i < lines.length; i++) if (/^error\[/.test(lines[i])) errors.push(i);
  if (errors.length === 0) { noteFinding("silent", `${r.status}`, `exit ${r.status} with no error line: ${lines.filter(Boolean).slice(0, 2).join(" | ").slice(0, 200)}`, file, source, labels, index); continue; }
  for (const i of errors) {
    const near = lines.slice(i + 1, i + 4).join("\n");
    if (!/^\s*--> |^source\[/m.test(near)) { const code = /^error\[(\w+)\]/.exec(lines[i])[1]; noteFinding("nopos", `${use.name}:${code}`, `${lines[i].slice(0, 160)}`, file, source, labels, index); }
  }
  const inner = /internal compiler|stack overflow|Segmentation|out of memory|unreachable|error\[(E_IR_[A-Z_]*|E_LLVM_[A-Z_]*)\]/i.exec(stderr);
  if (inner) noteFinding("internal", `${use.name}:${inner[0].slice(0, 60)}`, stderr.split("\n").filter((l) => /^error\[(E_IR_|E_LLVM_)|internal compiler|stack overflow|out of memory|unreachable/i.test(l)).slice(0, 2).join(" | ").slice(0, 220), file, source, labels, index);
}
console.log(JSON.stringify(tally)); for (const f of findings) console.log(f);
process.exit(findings.length ? 1 : 0);
