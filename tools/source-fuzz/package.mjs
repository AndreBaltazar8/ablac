// Hostile package files for the compiler: an abla.toml of a project in tests/cases, or an abla.lock beside a program that imports a
// package it locks, mutated with the manifest and lock languages' own pieces (tables, keys, quotes, escapes, long and deep values,
// odd bytes, repeated records, truncation), the project copied to a work folder of its own and its entry built under
// the same time and address-space limit (to an object, `build --offline`: nothing is fetched), judged as fuzz.mjs judges: a crash, a hang, a failed compile with no
// error line, an error line with no source position, or an internal error. Usage:
//   node tools/source-fuzz/package.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]
// Each finding's mutated file is kept in OUTDIR/<kind>-<n>.toml or .lock (the project it went into named in OUTDIR/findings.txt with
// the seed and index); mutant N of seed S is made from the stream of S and N alone (FUZZ_FIRST=N, COUNT 1 repeats it).
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const [compiler, seedText, countText, outDir, secondsText = "30", gigabytesText = "8"] = process.argv.slice(2);
if (!compiler || !seedText || !countText || !outDir) { console.error("usage: package.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]"); process.exit(2); }
const seed = Number(seedText), count = Number(countText), seconds = Number(secondsText), gigabytes = Number(gigabytesText);
fs.mkdirSync(outDir, { recursive: true });
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");

// mulberry32: the whole stream is a function of (seed, index).
function stream(a) { return () => { a |= 0; a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

// The projects: each directory of tests/cases with an abla.toml, small enough to copy, and its entry (the manifest's `entry`, else main.ab).
const projects = [];
(function walk(dir) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { walk(p); continue; }
    if (e.name !== "abla.toml") continue;
    const text = fs.readFileSync(p, "utf8");
    const declared = /^\s*entry\s*=\s*"([^"]+)"/m.exec(text);
    const entry = declared ? declared[1] : "main.ab";
    if (!fs.existsSync(path.join(dir, entry))) continue;
    let bytes = 0; let files = 0;
    (function size(d) { for (const f of fs.readdirSync(d, { withFileTypes: true })) { const q = path.join(d, f.name); if (f.isDirectory()) size(q); else { bytes += fs.statSync(q).size; files++; } } })(dir);
    if (bytes < 400000 && files < 200) projects.push({ dir, entry });
  }
})(path.join(root, "tests/cases"));
projects.sort((a, b) => (a.dir < b.dir ? -1 : 1));

// The locks: records of each provider in the repository's lock format (tools/abla-test-driver/abla.lock), each beside a program
// importing its first package. Nothing is fetched: every compile is --offline with a package cache of its own (ABLA_PACKAGE_CACHE
// in the work folder), and every source is the loopback's discard port, which refuses a connection.
const lockSeeds = [];
const record = (name, provider, extra) => `[[package]]\nname = "${name}"\nprovider = "${provider}"\n${extra}revision = "${"a".repeat(40)}"\ndigest = "${"b".repeat(40)}"\nentry = "src/${name}.ab"\n`;
lockSeeds.push(`version = 2\n\n${record("alpha", "git", 'identity = "git:https://127.0.0.1:9/alpha.git"\nsource = "https://127.0.0.1:9/alpha.git"\nselector-kind = "tag"\nselector = "v1.0.0"\n')}\n${record("beta", "path", 'identity = "path:../beta"\nsource = "../beta"\nselector-kind = "head"\nselector = "HEAD"\n')}`);
lockSeeds.push(`# one package\nversion = 2\n\n${record("gamma", "git", 'identity = "git:https://127.0.0.1:9/gamma.git"\nsource = "https://127.0.0.1:9/gamma.git"\nselector-kind = "branch"\nselector = "main"\n')}`);
lockSeeds.push(`version = 2\n\n${record("delta", "git", 'identity = "git:https://127.0.0.1:9/delta.git"\nsource = "https://127.0.0.1:9/delta.git"\nselector-kind = "head"\nselector = "HEAD"\n')}`);

const pieces = ["[", "]", "[[", "]]", "[package]", "[[package]]", "[dependencies]", "[exports]", "[project]", "=", "==", "\"", "'", "\"\"\"", "'''", "\\", "\\u", "\\U0010FFFF", "\\uD800", "\\x00", "#", ",", "{", "}", ".", "..", "../", "../../", "/", "//", "C:\\", "~", "$", "${HOME}", "name", "entry", "version", "provider", "identity", "source", "selector-kind", "selector", "revision", "digest", "dependencies", "exports", "imports", "compileCapabilities", "nativeLibraries", "trusted", "package", "true", "false", "0", "-1", "01", "1e999", "9223372036854775808", "0x10", "+1", "nan", "inf", "1979-05-27", "\u0000", "\u007f", "\u00e9", "\ud83d\ude00", "\uFEFF", "\u2028", "\r", "\r\n", "\t", " ", "\n", "\n\n"];
const nests = ["[", "{a=", "[[", "\"a\".", "a."];

const mutate = (rand, text, label) => {
  const pick = (n) => Math.floor(rand() * n);
  let s = text;
  const lines = () => s.split("\n");
  // A file grows to at most 16 MiB per mutation (several repeats of a long line outgrew a JavaScript string; seed 9214).
  const most = 16 << 20;
  const times = (unit, count) => Math.max(1, Math.min(count, Math.floor(most / Math.max(1, unit.length + 1))));
  const n = 1 + pick(3);
  for (let k = 0; k < n; k++) {
    const at = pick(s.length + 1);
    switch (pick(14)) {
      case 0: s = s.slice(0, at) + s.slice(at + 1 + pick(12)); label.push("delete"); break;
      case 1: s = s.slice(0, at) + pieces[pick(pieces.length)] + s.slice(at); label.push("insert-piece"); break;
      case 2: { const t = pieces[pick(pieces.length)]; s = s.slice(0, at) + t + s.slice(at + t.length); label.push("replace-piece"); break; }
      case 3: { const l = lines(); const i = pick(l.length); l.splice(pick(l.length + 1), 0, l[i]); s = l.join("\n"); label.push("duplicate-line"); break; }
      case 4: { const l = lines(); const i = pick(l.length); l.splice(i, 1); s = l.join("\n"); label.push("drop-line"); break; }
      case 5: { const l = lines(); const i = pick(l.length), j = pick(l.length); [l[i], l[j]] = [l[j], l[i]]; s = l.join("\n"); label.push("swap-lines"); break; }
      case 6: { const o = nests[pick(nests.length)]; s = s.slice(0, at) + o.repeat(50 + pick(20000)) + s.slice(at); label.push("deep-open"); break; }
      case 7: s = s.slice(0, at) + "x".repeat(1 + pick(2000000)) + s.slice(at); label.push("long-run"); break;
      case 8: s = s.slice(0, at) + "9".repeat(10 + pick(100000)) + s.slice(at); label.push("long-number"); break;
      case 9: { const l = lines(); const i = pick(l.length); const copies = Array(times(l[i], 100 + pick(20000))).fill(l[i]); l.splice(i, 0, ...copies); s = l.join("\n"); label.push("repeat-line"); break; }
      case 10: { const block = s.slice(pick(s.length), s.length).slice(0, 1 + pick(400)); s = s + ("\n" + block).repeat(times(block, 10 + pick(3000))); label.push("repeat-block"); break; }
      case 11: s = s.slice(0, at); label.push("truncate"); break;
      case 12: { const i = pick(s.length), j = pick(s.length); if (i < s.length && j < s.length) { const a = s.split(""); [a[i], a[j]] = [a[j], a[i]]; s = a.join(""); } label.push("swap-chars"); break; }
      case 13: s = s.slice(0, at) + "\"" + "y".repeat(1 + pick(100000)) + s.slice(at); label.push("open-string"); break;
    }
    if (s.length > most) s = s.slice(0, most);
  }
  return s;
};

const limit = (command, args) => ["prlimit", [`--as=${gigabytes * 1073741824}`, "--", command, ...args]];
const findings = []; const seen = new Set(); const tally = { runs: 0, ok: 0, refused: 0 };
const noteFinding = (kind, key, detail, where, file, source, labels, index) => {
  tally[kind] = (tally[kind] ?? 0) + 1; if (seen.has(kind + ":" + key)) return; seen.add(kind + ":" + key);
  const n = findings.length; const out = path.join(outDir, `${kind}-${n}.${file === "abla.lock" ? "lock" : "toml"}`); fs.writeFileSync(out, source);
  const line = `${kind} seed ${seed} index ${index} ${file} of ${where} mutations ${labels.join(",")} size ${source.length}: ${detail}\n  kept ${out}`;
  findings.push(line); fs.appendFileSync(path.join(outDir, "findings.txt"), line + "\n");
};
// The package cache a compile would use without ABLA_PACKAGE_CACHE (src/package.ab, bootstrapPackageCacheRoot): nothing may appear or
// change in it during the run (a fetch, or a cache fill despite --offline), and the run fails if anything does.
const realCache = process.env.ABLA_PACKAGE_CACHE || (process.env.XDG_CACHE_HOME ? path.join(process.env.XDG_CACHE_HOME, "abla")
  : (process.env.HOME ? path.join(process.env.HOME, ".cache/abla") : ""));
const cacheState = () => {
  const entries = new Map();
  if (realCache === "" || !fs.existsSync(realCache)) return entries;
  (function walk(dir) {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, e.name);
      entries.set(p, fs.lstatSync(p).mtimeMs);
      if (e.isDirectory()) walk(p);
    }
  })(realCache);
  return entries;
};
const cacheBefore = cacheState();
const cacheChanged = () => {
  const changed = [];
  for (const [p, mtime] of cacheState()) if (cacheBefore.get(p) !== mtime) changed.push(p);
  return changed;
};
const first = Number(process.env.FUZZ_FIRST ?? 0);
const work = path.join(outDir, "work");
for (let index = first; index < first + count; index++) {
  // (Every 25 runs too, so a run that fetched stops at once rather than at its end.)
  if ((index - first) % 25 === 24 && cacheChanged().length > 0) {
    console.error(`package fuzz: the real package cache ${realCache} changed by index ${index} (a fetch?):\n${cacheChanged().slice(0, 20).join("\n")}`);
    process.exit(3);
  }
  const rand = stream((seed * 1000003 + index) | 0);
  fs.rmSync(work, { recursive: true, force: true });
  fs.mkdirSync(work, { recursive: true });
  const labels = []; let file; let where; let entry; let source;
  if (lockSeeds.length > 0 && rand() < 0.4) {
    // A lock beside a program importing the lock's first package (the import reads it, as the build plan's identity does).
    const lock = lockSeeds[Math.floor(rand() * lockSeeds.length)];
    const name = /name\s*=\s*"([^"]+)"/.exec(lock)?.[1] ?? "alpha";
    fs.writeFileSync(path.join(work, "abla.toml"), 'name = "fuzz"\nentry = "main.ab"\n');
    fs.writeFileSync(path.join(work, "main.ab"), `import "package/${name}"\n\nfun main: int = 0\n`);
    file = "abla.lock"; where = `a program importing package/${name}`; entry = "main.ab";
    labels.push("lock"); source = mutate(rand, lock, labels);
  } else {
    const project = projects[Math.floor(rand() * projects.length)];
    fs.cpSync(project.dir, work, { recursive: true });
    file = "abla.toml"; where = path.relative(root, project.dir); entry = project.entry;
    labels.push("manifest"); source = mutate(rand, fs.readFileSync(path.join(project.dir, "abla.toml"), "utf8"), labels);
  }
  fs.writeFileSync(path.join(work, file), source);
  // `build --offline` (`--emit-llvm` installs locked packages online, with no offline form), to an object only, with no build cache.
  const [cmd, args] = limit(compiler, ["build", entry, "--offline", "--emit", "object", "--fast", "--no-cache", "-o", path.join(work, "out.o")]);
  const r = spawnSync(cmd, args, { cwd: work, timeout: seconds * 1000, killSignal: "SIGKILL", stdio: ["ignore", "ignore", "pipe"], maxBuffer: 1 << 28,
    env: { ...process.env, ABLA_DEBUG: "0", ABLA_PACKAGE_CACHE: path.join(work, ".package-cache"), ABLA_CACHE_DIR: path.join(work, ".build-cache"),
      GIT_CONFIG_NOSYSTEM: "1", GIT_TERMINAL_PROMPT: "0" } });
  tally.runs++;
  const stderr = (r.stderr ?? Buffer.alloc(0)).toString("latin1");
  if (r.error && r.error.code === "ETIMEDOUT") { noteFinding("hang", `${file}:${labels.join(",")}`, `no answer in ${seconds} s`, where, file, source, labels, index); continue; }
  if (r.signal) { noteFinding("crash", `${file}:${r.signal}`, `signal ${r.signal}; ${stderr.split("\n").slice(-3).join(" | ").slice(0, 200)}`, where, file, source, labels, index); continue; }
  if (r.status === 0) { tally.ok++; continue; }
  tally.refused++;
  const lines = stderr.split("\n"); const errors = []; for (let i = 0; i < lines.length; i++) if (/^error\[/.test(lines[i])) errors.push(i);
  if (errors.length === 0) { noteFinding("silent", `${file}:${r.status}`, `exit ${r.status} with no error line: ${lines.filter(Boolean).slice(0, 2).join(" | ").slice(0, 200)}`, where, file, source, labels, index); continue; }
  for (const i of errors) {
    const near = lines.slice(i + 1, i + 4).join("\n");
    // A locked package missing from the cache (offline) is about the cache, not a line of a file: no place is right.
    if (/^error\[E_PACKAGE_OFFLINE_MISS\]/.test(lines[i])) continue;
    if (!/^\s*--> |^source\[/m.test(near)) { const code = /^error\[(\w+)\]/.exec(lines[i])[1]; noteFinding("nopos", `${file}:${code}`, `${lines[i].slice(0, 160)}`, where, file, source, labels, index); }
  }
  const inner = /internal compiler|stack overflow|Segmentation|out of memory|unreachable|error\[(E_IR_[A-Z_]*|E_LLVM_[A-Z_]*)\]/i.exec(stderr);
  if (inner) noteFinding("internal", `${file}:${inner[0].slice(0, 60)}`, stderr.split("\n").filter((l) => /^error\[(E_IR_|E_LLVM_)|internal compiler|stack overflow|out of memory|unreachable/i.test(l)).slice(0, 2).join(" | ").slice(0, 220), where, file, source, labels, index);
}
fs.rmSync(work, { recursive: true, force: true });
console.log(JSON.stringify(tally)); for (const f of findings) console.log(f);
const touched = cacheChanged();
if (touched.length > 0) {
  console.error(`package fuzz: the real package cache ${realCache} changed during the run (a fetch?):\n${touched.slice(0, 20).join("\n")}`);
  process.exit(3);
}
process.exit(findings.length ? 1 : 0);
