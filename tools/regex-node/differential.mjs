// abla/regex against JavaScript's RegExp (V8's, with the u and d flags) on random patterns and texts.
//
//   differential.mjs OUR_RUN_PROGRAM [PATTERNS=4000] [SEED=1]    the program of tools/regex-node/run.ab, built
//
// Patterns are generated from the syntax both engines have (literals with multi-byte characters, ., classes, \d \w \s and their negations, ^ $ \b \B, groups numbered, named and
// non-capturing, alternation, greedy and lazy repetition with counts), a third of them damaged (a character deleted, doubled, swapped, or a special one inserted); texts are random strings of
// a small alphabet with multi-byte characters and newlines. For each pair what we and JavaScript give is compared: whether it compiles, find (the leftmost match, its span and its groups),
// findAll, a match of the whole text, and replace(text, "[$0]"), all in byte offsets. The cases JavaScript's own rules make a difference of the languages are left out of the comparison and
// counted apart: a group inside a repetition that can run twice (JavaScript clears a group at the start of each round, RE2-style engines keep its last value), and a pattern JavaScript refuses in
// both of its modes. A FINDING is a pattern we take and JavaScript refuses in both modes (except the listed forms), or any result that differs where the languages agree. Then the
// patterns that make a backtracking engine take exponential time are timed in both: ours must answer in under 2 s each (the bound the documentation gives is linear), JavaScript is only
// timed with a 2 s cut-off to show the difference.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

let seed = BigInt(process.argv[4] ?? 1);
const rnd = (n) => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number((seed >> 33n) % BigInt(n)); };
const pick = (a) => a[rnd(a.length)];
const literals = ["a", "b", "c", "x", "0", "_", "-", "é", "😀", "ß", " "];
const classes = ["[abc]", "[^a]", "[a-c0-9]", "[^\\d]", "[\\w-]", "[é-ü]", "[😀a]", "[\\s\\d]", "[a-cx-z]", "[^\\n]", "[.]"];
const escapes = ["\\d", "\\w", "\\s", "\\D", "\\W", "\\S", "\\n", "\\t", "\\.", "\\x41", "\\u00e9"];
let groupNames = 0;
function gen(depth, ctx) {
  const alt = rnd(10) < 2 && depth > 0 ? 1 + rnd(3) : 0;
  const branches = [];
  for (let b = 0; b <= alt; b++) {
    const items = 1 + rnd(4); let s = "";
    for (let i = 0; i < items; i++) s += item(depth, ctx);
    branches.push(s);
  }
  return branches.join("|");
}
function item(depth, ctx) {
  const r = rnd(20); let atom, repeatable = true;
  if (r < 7) atom = pick(literals);
  else if (r < 9) atom = ".";
  else if (r < 12) atom = pick(classes);
  else if (r < 14) atom = pick(escapes);
  else if (r < 16) { atom = pick(["^", "$", "\\b", "\\B"]); repeatable = false; }
  else if (depth < 3) {
    const kind = rnd(4);
    if (kind === 0) { ctx.captures++; atom = `(${gen(depth + 1, { ...ctx, inLoop: ctx.inLoop })})`; }
    else if (kind === 1) { ctx.captures++; atom = `(?<g${groupNames++}>${gen(depth + 1, ctx)})`; }
    else atom = `(?:${gen(depth + 1, ctx)})`;
  } else atom = pick(literals);
  if (!repeatable || rnd(10) >= 4) return atom;
  const q = pick(["*", "+", "?", "{2}", "{1,3}", "{0,2}", "{2,}", "*?", "+?", "??", "{1,2}?"]);
  return atom + q;
}
// does the pattern put a capturing group inside a repetition that can run twice (or a nullable loop)?
const groupInLoop = (p) => /\((?!\?:)[^()]*\)[*+]|\((?!\?:)[^()]*\)\{(?!1\}|0,1\}|,1\})/.test(p) || /\)[*+{]/.test(p) && /\((?!\?:)/.test(p);
function damage(p) {
  const kind = rnd(5), at = rnd(p.length + 1), chars = [...p]; const i = Math.min(at, chars.length);
  if (kind === 0) chars.splice(i, 1);
  else if (kind === 1) chars.splice(i, 0, chars[i] ?? "a");
  else if (kind === 2 && chars.length > 1) { const j = Math.min(i + 1, chars.length - 1); [chars[i], chars[j]] = [chars[j], chars[i]]; }
  else chars.splice(i, 0, pick(["(", ")", "[", "]", "{", "}", "*", "+", "?", "|", "\\", "^", "$", "{2,1}", "(?", "(?=", "(?<", "\\1", "\\k<x>", "(?i)", "**", "+?+", "[b-a]", "\\p{L}", "\\c", "{", "\\_", "\\-"]));
  return chars.join("");
}
const alphabet = ["a", "b", "c", "x", "0", "_", "-", "é", "😀", "ß", " ", "\n", "A", "5", ".", "\t"];
const text = () => { const n = rnd(18); let s = ""; for (let i = 0; i < n; i++) s += pick(alphabet); return s; };
const bytes = (s, i) => Buffer.byteLength(s.slice(0, i));
function js(pattern) { let umode = null, plain = null; try { umode = new RegExp(pattern, "u"); } catch (e) {} try { plain = new RegExp(pattern); } catch (e) {} return { umode, plain }; }
function spansOf(m, t) { if (!m) return "none"; return m.indices.map((p) => (p ? `${bytes(t, p[0])},${bytes(t, p[1])}` : "-1,-1")).join(";"); }
// A group (or any bracketed part) under a repetition whose body can match the empty string: JavaScript refuses an empty round after the minimum, RE2-style engines stop the loop at it, so the
// whole-match spans of such patterns can differ (the documentation names it for the groups; the spans differ too in JavaScript); the patterns with one are left out of the match comparison.
function nullableLoop(p) {
  const stack = []; let inClass = false;
  for (let i = 0; i < p.length; i++) {
    const c = p[i];
    if (c === "\\") { i++; continue; }
    if (inClass) { if (c === "]") inClass = false; continue; }
    if (c === "[") { inClass = true; continue; }
    if (c === "(") stack.push(i);
    else if (c === ")" && stack.length) {
      const open = stack.pop(); const rest = p.slice(i + 1);
      if (/^(?:[*+]|\{\d*,?\d*\})/.test(rest) && !/^\{(?:1|0,1|,1)\}/.test(rest)) {
        const body = p.slice(open + 1, i).replace(/^\?(?::|<[A-Za-z_][A-Za-z0-9_]*>)/, "");
        try { if (new RegExp(`(?:${body})`, "u").exec("") !== null || /\\[bB]|\^|\$/.test(body)) return true; } catch (e) { return true; }
      }
    }
  }
  return false;
}
// JavaScript's search is not ours in two places the documentation names or JavaScript's own engine is odd, and a case there is compared on what is the same:
//   - after an empty match JavaScript moves on by one character, while this engine (as Python 3.7) looks again at the same place for a match that is not empty: findAll and replace are only
//     compared when no match in the text is empty;
//   - V8 can match between the two halves of a surrogate pair (\B does): a match whose index is inside a pair is left out (the case is counted as such).
function jsResults(pattern, t) {
  const re = new RegExp(pattern, "ud"); const found = re.exec(t); const find = spansOf(found, t);
  const all = []; let empty = false, midPair = found !== null && midPairAt(t, found.index);
  for (const m of t.matchAll(new RegExp(pattern, "gud"))) { all.push(`${bytes(t, m.index)},${bytes(t, m.index + m[0].length)}`); if (m[0].length === 0) empty = true; if (midPairAt(t, m.index) || midPairAt(t, m.index + m[0].length)) midPair = true; }
  const fullMatch = new RegExp(`^(?:${pattern})$`, "ud").exec(t); const full = spansOf(fullMatch, t);
  const replaced = Buffer.from(t.replace(new RegExp(pattern, "gu"), (m0) => `[${m0}]`)).toString("hex");
  return { line: `OK ${find} | ${all.join(" ")} | ${full} | ${replaced}`, empty, midPair, find, all: all.join(" "), full, replaced };
}
const midPairAt = (t, i) => i > 0 && i < t.length && t.charCodeAt(i - 1) >= 0xd800 && t.charCodeAt(i - 1) < 0xdc00 && t.charCodeAt(i) >= 0xdc00 && t.charCodeAt(i) < 0xe000;
const count = Number(process.argv[3] ?? 4000);
const cases = [];
for (let i = 0; i < count; i++) {
  const ctx = { captures: 0, inLoop: false }; groupNames = 0;
  let p = gen(0, ctx); if (rnd(3) === 0) p = damage(p); if (rnd(12) === 0) p = damage(p);
  const t = []; for (let k = 0; k < 4; k++) t.push(text());
  cases.push({ p, texts: t });
}
const dir = fs.mkdtempSync(path.join(process.env.REGEX_NODE_TMP ?? os.tmpdir(), "regex-node-"));
const lines = []; const meta = [];
for (const c of cases) for (const t of c.texts) { lines.push(`${Buffer.from(c.p).toString("hex")} ${Buffer.from(t).toString("hex")}`); meta.push({ p: c.p, t }); }
fs.writeFileSync(path.join(dir, "cases.txt"), lines.join("\n") + "\n");
const r = spawnSync(process.argv[2], ["match", path.join(dir, "cases.txt")], { encoding: "utf8", maxBuffer: 1 << 30, timeout: 900000 });
const out = r.stdout.split("\n").filter((l) => l.length); if (out.length !== meta.length) console.log(`the run program gave ${out.length} lines for ${meta.length} cases (status ${r.status}) ${String(r.stderr).slice(0, 300)}`);
const tally = { compared: 0, same: 0, bothRefuse: 0, oursRefusesJsTakes: 0, jsRefusesBothModes: 0, jsRefusesUOnly: 0, groupsInLoopSkipped: 0, emptyMatchSkipped: 0, midPairSkipped: 0, nullableLoopSkipped: 0, differ: 0 };
const findings = [], examples = { oursRefuses: new Map(), jsUOnly: new Map(), jsBoth: new Map() };
const note = (map, key, p) => { if (!map.has(key)) map.set(key, []); if (map.get(key).length < 30) map.get(key).push(p); };
const seenPattern = new Set();
for (let i = 0; i < meta.length; i++) {
  const { p, t } = meta[i]; const ours = out[i] ?? "(no line)"; const { umode, plain } = js(p);
  const first = !seenPattern.has(p); seenPattern.add(p);
  if (ours === "C") {
    if (first) { if (umode) { tally.oursRefusesJsTakes++; note(examples.oursRefuses, "u", p); } else tally.bothRefuse++; }
    continue;
  }
  if (!umode) { // JavaScript refuses it in the u mode
    if (first) { if (plain) { tally.jsRefusesUOnly++; note(examples.jsUOnly, "u-only", p); } else { tally.jsRefusesBothModes++; findings.push(`FINDING [compile] ours takes ${JSON.stringify(p)}, JavaScript refuses it in both modes`); note(examples.jsBoth, "both", p); } }
    continue;
  }
  tally.compared++;
  const jr = jsResults(p, t);
  if (jr.midPair) { tally.midPairSkipped++; continue; }
  if (nullableLoop(p)) { tally.nullableLoopSkipped++; continue; }
  let a = ours, b = jr.line;
  if (jr.empty) { // findAll and replace follow another rule after an empty match: find and the whole-text match only
    tally.emptyMatchSkipped++; const head = (s) => s.split(" | ").filter((_, k) => k === 0 || k === 2).join(" | "); a = head(a); b = head(b);
  }
  if (groupInLoop(p)) { // the groups differ by design: the whole-match spans only
    tally.groupsInLoopSkipped++; const strip = (s) => s.replace(/(\d+,\d+)(;-?\d+,-?\d+)+/g, "$1");
    a = strip(a); b = strip(b);
  }
  const expected = jr.line;
  if (a === b) tally.same++; else { tally.differ++; if (findings.length < 60) findings.push(`FINDING [match] ${JSON.stringify(p)} on ${JSON.stringify(t)}: ours ${ours.slice(0, 200)} | JavaScript ${expected.slice(0, 200)}`); }
}
console.log(`${cases.length} patterns x 4 texts = ${meta.length} cases`);
console.log(JSON.stringify(tally));
const show = (title, map) => { for (const [k, v] of map) console.log(`${title} ${k}: ${v.map((x) => JSON.stringify(x)).join(" ")}`); };
show("ours refuses, JavaScript (u) takes, e.g.", examples.oursRefuses); show("ours takes, JavaScript refuses in the u mode only, e.g.", examples.jsUOnly);
// ---- the patterns that make a backtracking engine exponential
const red = spawnSync(process.argv[2], ["redos"], { encoding: "utf8", timeout: 900000 });
console.log("--- ours on the pathological patterns:"); let slow = 0;
for (const line of red.stdout.split("\n")) { if (!line) continue; console.log(line); const ms = Number(line.split(" ").at(-1)); if (!/findAll \(unbounded\)|within/.test(line) && ms > 2000) { slow++; findings.push(`FINDING [time] ${line}`); } if (/within/.test(line) && !/zero|negative/.test(line) && !/ (exhausted|match|miss) /.test(line)) findings.push(`FINDING [within] ${line}`); if (/within \d+ exhausted/.test(line) === false && /(a\+\)\+\$|\(a\|aa\)\*b) findWithin/.test(line) && !/exhausted|miss/.test(line)) findings.push(`FINDING [within] ${line}`); if (/(zero|negative) budget within \S+ (match|miss)/.test(line) && /match/.test(line)) findings.push(`FINDING [within] ${line}`); }
const jsTime = (pattern, input) => { const started = Date.now(); const worker = spawnSync(process.execPath, ["-e", `const t=Date.now();const r=new RegExp(process.argv[1]).exec(process.argv[2]);console.log(r?"match":"nomatch")`, pattern, input], { encoding: "utf8", timeout: 2000 }); return worker.error ? `> 2000 ms (cut off)` : `${Date.now() - started} ms`; };
console.log("--- JavaScript (V8) on three of them, 2 s cut-off:");
console.log(`(a+)+$ on a*40 b: ${jsTime("(a+)+$", "a".repeat(40) + "b")}`); console.log(`(a|aa)*b on a*60: ${jsTime("(a|aa)*b", "a".repeat(60))}`); console.log(`(x+x+)+y on x*40: ${jsTime("(x+x+)+y", "x".repeat(40))}`);
for (const f of findings.slice(0, 40)) console.log(f);
console.log(`regex-node: ${tally.compared} cases compared, ${tally.same} same, ${tally.differ} differ, ${findings.length} FINDING`);
fs.rmSync(dir, { recursive: true, force: true });
process.exit(findings.length > 0 ? 1 : 0);
