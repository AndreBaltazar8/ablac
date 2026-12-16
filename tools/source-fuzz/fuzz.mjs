// Hostile source for the compiler (the playground compiles whatever people type): repository .ab files, mutated (token swaps,
// deletions, truncation, deep nesting, huge literals, long identifiers, bad bytes), fed to `--emit-llvm` under a time and address-space
// limit. A finding is a crash (a signal), a hang (the time limit), a memory refusal that is not a diagnostic, a failed compile with no
// error line, or an error line with no source position. Usage:
//   node tools/source-fuzz/fuzz.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]
// Each finding's source is kept in OUTDIR/<kind>-<n>.ab with the seed and the mutation in OUTDIR/findings.txt; `node ... COMPILER SEED 1 OUTDIR`
// repeats one run: mutant N of seed S is made from the stream of S and N alone (FUZZ_FIRST=N, COUNT 1). FUZZ_CORPUS=stdlib (with
// FUZZ_MAX_SIZE, and FUZZ_ADD_MAIN=1 for a `fun main`) mutates the standard library's files instead; tools/source-fuzz/subparser.mjs
// mutates the text of $json, $regex, ... uses. FUZZ_CORPUS may name several directories, separated by commas; FUZZ_SYNTAX=1 adds the tokens of
// the newer syntax (character literals, enums, destructuring, the indexed for, downTo and step, Result and `when` over a sealed generic) to the
// pool the mutations draw from (a seed without it repeats as before); a name may also be one file.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const [compiler, seedText, countText, outDir, secondsText = "30", gigabytesText = "8"] = process.argv.slice(2);
if (!compiler || !seedText || !countText || !outDir) { console.error("usage: fuzz.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]"); process.exit(2); }
const seed = Number(seedText), count = Number(countText), seconds = Number(secondsText), gigabytes = Number(gigabytesText);
fs.mkdirSync(outDir, { recursive: true });
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");

// mulberry32: the whole stream is a function of (seed, index).
function stream(a) { return () => { a |= 0; a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

// The files mutated: tests/cases under 20000 bytes, or FUZZ_CORPUS (a directory of the repository, such as stdlib) under FUZZ_MAX_SIZE.
const corpus = process.env.FUZZ_CORPUS ?? "tests/cases", maxSize = Number(process.env.FUZZ_MAX_SIZE ?? 20000);
const fileTally = (dir, found) => { if (dir.endsWith(".ab")) { found.push(dir); return; } for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const p = path.join(dir, e.name); if (e.isDirectory()) fileTally(p, found); else if (e.name.endsWith(".ab")) { const s = fs.statSync(p).size; if (s > 0 && s < maxSize) found.push(p); } } };
const sources = [];
for (const part of corpus.split(",")) fileTally(path.join(root, part.trim()), sources);
sources.sort();
// (A file added to tests/cases moves every later pick of the same seed: FUZZ_SKIP=<regex> leaves files out to repeat an older run.)
if (process.env.FUZZ_SKIP) { const skip = new RegExp(process.env.FUZZ_SKIP); for (let i = sources.length - 1; i >= 0; i--) if (skip.test(sources[i])) sources.splice(i, 1); }

const tokenRe = /[A-Za-z_][A-Za-z0-9_]*|[0-9][0-9_.xXa-fA-F]*|"(?:[^"\\\n]|\\.)*"|\s+|[^\sA-Za-z0-9_"]/g;
const pool = ["(", ")", "[", "]", "{", "}", "<", ">", ",", ".", ":", ";", "=", "==", "=>", "->", "?", "!", "&&", "||", "+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "\"", "'", "`", "$", "${", "@", "#", "fun", "val", "var", "class", "if", "else", "while", "for", "in", "return", "import", "private", "trusted", "by", "lazy", "atomic", "match", "when", "null", "true", "false", "this", "is", "as", "\\", "\n", "/*", "*/", "//", "0", "-1", "9223372036854775807", "9223372036854775808", "1e999", "0x", "\"\"\"", "ä", "\u0000"];
// The newer syntax, one token or short phrase each: what a mutation inserts or swaps in with FUZZ_SYNTAX=1.
if (process.env.FUZZ_SYNTAX === "1") pool.push("enum", "downTo", "step", "until", "..", "'a'", "'\\n'", "'\\x41'", "'\\u{41}'", "''", "'ab'", "'\\'", "'", "val (a, b) = ", "var (_, b) = ", "for ((a, b) in ", "for (i, x in ", "for (i, (a, b) in ", "for (i in 9 downTo 0 step 3) ", "(a, (b, c))", "_", "Result<int>", "Ok<int>(", "Err<int>(", "failed<int>(", "is Ok<int> -> ", "is Err<int> -> ", "?? return", "sealed interface ", "enum E { A, B = 5, C }", "E.fromValue(", ".value", "const ", "@unroll ");
const mutate = (rand, text, label) => {
  const pick = (n) => Math.floor(rand() * n);
  const tokens = text.match(tokenRe) ?? [text];
  const chain = Number(process.env.FUZZ_CHAIN ?? 0);
  const n = Math.max(1, 1 + pick(3)) + (chain > 0 ? pick(chain + 1) : 0); // FUZZ_CHAIN=8: up to 8 more mutations on top (a seed without it repeats as before)
  let t = tokens.slice();
  for (let k = 0; k < n; k++) {
    const kind = pick(18); const at = pick(Math.max(1, t.length));
    switch (kind) {
      case 0: t.splice(at, 1 + pick(3)); label.push("delete-token"); break;
      case 1: { const j = pick(t.length); [t[at], t[j]] = [t[j], t[at]]; label.push("swap-tokens"); break; }
      case 2: t.splice(at, 0, t[pick(t.length)] ?? ""); label.push("duplicate-token"); break;
      case 3: t[at] = pool[pick(pool.length)]; label.push("replace-with-pool"); break;
      case 4: t.splice(at, 0, pool[pick(pool.length)]); label.push("insert-pool"); break;
      case 5: { const o = ["(", "[", "{", "<", "-", "!", "if (1) ", "{ "][pick(8)]; t.splice(at, 0, o.repeat(100 + pick(30000))); label.push("deep-open"); break; }
      case 6: { const depth = 100 + pick(5000); t.splice(at, 0, "a + (".repeat(depth) + "1" + ")".repeat(depth)); label.push("deep-expression"); break; }
      case 7: t.splice(at, 0, "9".repeat(10 + pick(200000))); label.push("huge-number"); break;
      case 8: t.splice(at, 0, "\"" + "x".repeat(pick(2000000)) + "\""); label.push("huge-string"); break;
      case 9: t.splice(at, 0, "[" + "1, ".repeat(pick(200000)) + "1]"); label.push("huge-array"); break;
      case 10: t.splice(at, 0, "q".repeat(1 + pick(300000))); label.push("long-identifier"); break;
      case 11: t.splice(at, 0, ["\u0000", "�", "é", "😀", "\r\n", " ", "﻿", "\x7f", "\x1b"][pick(9)]); label.push("odd-char"); break;
      case 12: t = t.slice(0, at); label.push("truncate"); break;
      case 13: t.splice(at, 0, "\"${".repeat(1 + pick(2000))); label.push("string-interpolation-nest"); break;
      case 14: t.splice(at, 0, "fun f(x: int): int = ".repeat(1 + pick(3000))); label.push("repeat-declaration"); break;
      case 15: t.splice(at, 0, "{ x -> ".repeat(100 + pick(5000))); label.push("lambda-nest"); break;
      case 16: t.splice(at, 0, "<".repeat(50 + pick(5000))); label.push("generic-open"); break;
      case 17: { const i = pick(t.length), j = Math.min(t.length, i + 1 + pick(200)); t.splice(at, 0, ...t.slice(i, j)); label.push("duplicate-range"); break; }
    }
  }
  return t.join("");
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
// FUZZ_KNOWN_NOPOS=E_A,E_B: error codes that have no position by design (E_NO_MAIN after a mutation broke `fun main`, a build node that
// --emit-llvm cannot run); their lines are not nopos findings. Empty by default.
const knownNopos = new Set((process.env.FUZZ_KNOWN_NOPOS ?? "").split(",").filter(Boolean));
// test-backend-unsupported-stops.sh intentionally reaches the backend.
// Mutating only its leading comments can reproduce the exact refusal.
// Keep checking any changed code, missing position or extra diagnostic.
function expectedBackendStop(file, original, source, work, stderr) {
  if (file !== path.join(root, "tests/cases/backend-unsupported-stops/main.ab")) return false;
  const comments = /^(?:\/\/[^\r\n\0]*\n){2}/;
  if (!comments.test(source) || source.replace(comments, "") !== original.replace(comments, "")) return false;
  return stderr === [
    'error[E_LLVM_INSTRUCTION_UNSUPPORTED]: function `cString` cannot lower result `4` `extern.intrinsic` target `nativeStaticAllocate`',
    `  --> ${work}:7:14`,
    "error[E_IR_EMISSION]: LLVM IR emission or module verification failed (failure 1 of 1)",
    "LLVM compilation failed: 0 parser, 0 extension, 0 semantic, 1 IR, 1 total error(s)",
    ""
  ].join("\n");
}
for (let index = first; index < first + count; index++) {
  const rand = stream((seed * 1000003 + index) | 0);
  const file = sources[Math.floor(rand() * sources.length)];
  const original = fs.readFileSync(file, "utf8");
  const labels = []; let source = mutate(rand, original, labels);
  // FUZZ_ADD_MAIN=1: a module with no `fun main` (the standard library's) gets one, so it is checked whole and not refused for E_NO_MAIN.
  if (process.env.FUZZ_ADD_MAIN === "1" && !/\bfun main\b/.test(source)) source += "\nfun main: int = 0\n";
  const work = path.join(outDir, "work.ab"); fs.writeFileSync(work, source);
  const [cmd, args] = limit(compiler, ["--emit-llvm", work]);
  const r = spawnSync(cmd, args, { timeout: seconds * 1000, killSignal: "SIGKILL", stdio: ["ignore", "ignore", "pipe"], maxBuffer: 1 << 28, env: { ...process.env, ABLA_DEBUG: "0", ABLA_COMPILE_EVAL_TIME_LIMIT: process.env.ABLA_COMPILE_EVAL_TIME_LIMIT ?? "5" } });
  tally.runs++;
  const stderr = (r.stderr ?? Buffer.alloc(0)).toString("latin1");
  if (r.error && r.error.code === "ETIMEDOUT") { noteFinding("hang", labels.join(","), `no answer in ${seconds} s`, file, source, labels, index); continue; }
  if (r.signal) { noteFinding("crash", `${r.signal}:${labels.join(",")}`, `signal ${r.signal}; ${stderr.split("\n").slice(-3).join(" | ").slice(0, 200)}`, file, source, labels, index); continue; }
  if (r.status === 0) { tally.ok++; continue; }
  tally.refused++;
  if (r.status === 1 && expectedBackendStop(file, original, source, work, stderr)) continue;
  const lines = stderr.split("\n"); const errors = []; for (let i = 0; i < lines.length; i++) if (/^error\[/.test(lines[i])) errors.push(i);
  if (errors.length === 0) { noteFinding("silent", `${r.status}`, `exit ${r.status} with no error line: ${lines.filter(Boolean).slice(0, 2).join(" | ").slice(0, 200)}`, file, source, labels, index); continue; }
  // A build node --emit-llvm cannot run (E_BUILD_COMMAND_UNSUPPORTED) leaves what depends on its result unevaluated: the errors after it are no findings.
  const buildRefused = /^error\[E_BUILD_COMMAND_UNSUPPORTED\]/m.test(stderr);
  // A diagnostic's position may follow any number of help lines, so it is looked for up to the next error.
  for (const [n, i] of (buildRefused ? [] : errors).entries()) {
    const near = lines.slice(i + 1, errors[n + 1] ?? lines.length).join("\n");
    if (!/^\s*--> |^source\[/m.test(near)) { const code = /^error\[(\w+)\]/.exec(lines[i])[1]; if (!knownNopos.has(code)) noteFinding("nopos", code, `${lines[i].slice(0, 160)}`, file, source, labels, index); }
  }
  // An error of the back end for source the front end accepted, or the runtime giving up: the front end should have said it, with a position.
  const inner = /internal compiler|stack overflow|Segmentation|out of memory|panic: [^\n]*unreachable|error\[(E_IR_[A-Z_]*|E_LLVM_[A-Z_]*)\]/i.exec(stderr);
  if (inner) noteFinding("internal", inner[0].slice(0, 60), stderr.split("\n").filter((l) => /^error\[(E_IR_|E_LLVM_)|internal compiler|stack overflow|out of memory|panic: [^\n]*unreachable/i.test(l)).slice(0, 2).join(" | ").slice(0, 220), file, source, labels, index);
}
console.log(JSON.stringify(tally)); for (const f of findings) console.log(f);
process.exit(findings.length ? 1 : 0);
