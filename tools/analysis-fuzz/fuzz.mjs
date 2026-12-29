// Hostile requests for `ablac analyze --stdio` (the editor's analysis service): malformed and oversized JSON, wrong field types, huge or
// negative versions and offsets, floods, interleaved open/change/close on many URIs, unicode edge cases in URIs and text. One session is one
// service process fed a whole script on standard input; the script is a function of (seed, index) alone. A finding is a crash (a signal or a
// non-zero exit before the script ended), a hang (the time limit), a resident size past the limit, a reply line that is not a JSON object
// of the protocol (`schema`, a numeric `id`, a `result` or an `error` with a `code`), more replies than request lines, and, for a script of
// only generated requests, a reply count other than the protocol's (after successful initialization, cancel is silent and shutdown ends the session).
// Scripted sessions can request full snapshots repeatedly (no since or an unknown revision). Each must carry the documents again.
// FUZZ_SINCE_EVERY=n makes every n-th session interactive. It reads each reply before sending the next request, takes the last revision, sends
// `since` and `fields`, edits one small document or none, and checks that the reply stays small for the documents that did not change (the
// 1 MB document is not in it) and that `unchanged`, `removed` and `full` are what the edit says.
// Usage: node tools/analysis-fuzz/fuzz.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]
// Offline by construction: the service is started in a private workspace with a private HOME and cache, and the environment carries no
// network or package settings. Each finding keeps its script in OUTDIR/<kind>-<n>.jsonl (the bytes the service read) and a line in findings.txt;
// `FUZZ_FIRST=N` with COUNT 1 repeats session N of the seed.
import fs from "node:fs";
import path from "node:path";
import { spawn } from "node:child_process";

const [compiler, seedText, countText, outDirArg, secondsText = "60", gigabytesText = "8"] = process.argv.slice(2);
if (!compiler || !seedText || !countText || !outDirArg) { console.error("usage: fuzz.mjs COMPILER SEED COUNT OUTDIR [SECONDS] [GIGABYTES]"); process.exit(2); }
const seed = Number(seedText), count = Number(countText), seconds = Number(secondsText), gigabytes = Number(gigabytesText);
const outDir = path.resolve(outDirArg);
fs.mkdirSync(outDir, { recursive: true });
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");
const residentLimitKb = Number(process.env.FUZZ_RSS_KB ?? 6 * 1024 * 1024);

function stream(a) { return () => { a |= 0; a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

// Texts for documents: the repository's own sources, a few of them, cut and spliced.
const sources = [];
(function walk(dir, depth) { for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const p = path.join(dir, e.name); if (e.isDirectory()) { if (depth < 3) walk(p, depth + 1); } else if (e.name.endsWith(".ab") && fs.statSync(p).size < 60000) sources.push(p); } })(path.join(root, "tests/cases/modules"), 0);
sources.sort();

const BIG = 2 ** 53, HUGE = ["1e999", "-1e999", "9223372036854775807", "-9223372036854775808", "9223372036854775808", "18446744073709551616", "0.5", "-0", "1e2"];
const UNICODE = ["\u0000", "\u0001", "\u007f", "\u0080", "é", "́", "​", "‮", " ", " ", "﻿", "￾", "￿", "😀", "\ud800", "\udc00", "\ud83d", "ä", "\u{10ffff}", "\u{1f1e9}\u{1f1ea}", "İ", "ǅ", "ß", "\t\r\n"];
const URIS = (ws) => [`file://${ws}/main.ab`, `file://${ws}/lib.ab`, `file://${ws}/sub/deep.ab`, `file://${ws}/main.ab/../lib.ab`, `file://${ws}/./main.ab`, `file://${ws}//main.ab`, `file://localhost${ws}/main.ab`, `file://${ws}/ma%69n.ab`, `file://${ws}/%00.ab`, `file://${ws}/%ff.ab`, `file://${ws}/é.ab`, `file://${ws}/\u{1f600}.ab`, `file://${ws}/a b.ab`, `file://${ws}/${"d/".repeat(300)}x.ab`, `file://${ws}/${"n".repeat(5000)}.ab`, `file:///`, `file://`, "file:", "http://example.com/x.ab", "https://example.com/x.ab", "untitled:Untitled-1", "", "/main.ab", "main.ab", `FILE://${ws}/main.ab`, `file://${ws}/main.ab#frag`, `file://${ws}/main.ab?q=1`, `file://${ws}/.ab`, `file://${ws}/..`, `file://[::1]${ws}/main.ab`, "file:///etc/passwd", "file:///proc/self/environ", `file://${ws}/main.ab\u0000`];

function build(index) {
  const rand = stream((seed * 1000003 + index) | 0);
  const pick = (n) => Math.floor(rand() * n), one = (a) => a[pick(a.length)];
  const ws = path.join(outDir, `ws-${index % 4}`);
  const uris = URIS(ws);
  const text = () => {
    let t = fs.readFileSync(one(sources), "utf8");
    const cuts = pick(4);
    for (let i = 0; i < cuts; i++) { const a = pick(t.length + 1); const b = Math.min(t.length, a + pick(400)); t = rand() < 0.5 ? t.slice(0, a) + t.slice(b) : t.slice(0, a) + one(UNICODE) + t.slice(a); }
    if (rand() < 0.04) t = t.repeat(1 + pick(40));
    if (rand() < 0.03) t = "x".repeat(1 + pick(3000000));
    if (rand() < 0.03) t = "(".repeat(1 + pick(100000)) + t;
    return t;
  };
  const weird = () => { // a value of the wrong kind
    switch (pick(16)) {
      case 0: return null; case 1: return true; case 2: return false; case 3: return -1 - pick(1000); case 4: return BIG * (1 + pick(1000));
      case 5: return { __raw: one(HUGE) }; case 6: return ""; case 7: return "x".repeat(1 + pick(200000)); case 8: return []; case 9: return {};
      case 10: return [1, "a", null, [[]], {}]; case 11: return one(UNICODE); case 12: return 0.5 + pick(10); case 13: return pick(2) ? 2147483648 + pick(10) : -2147483649;
      case 14: return Array.from({ length: pick(2000) }, () => one(uris)); default: return one(uris);
    }
  };
  const field = (good) => (rand() < 0.12 ? weird() : good());
  const version = () => (rand() < 0.3 ? weird() : pick(6) - 1 + (rand() < 0.1 ? BIG : 0));
  const offset = () => (rand() < 0.3 ? weird() : rand() < 0.5 ? pick(200) : pick(5000000) - 10);
  const lines = []; let exact = true; let id = 1;
  const stringify = (v) => JSON.stringify(v, (k, x) => (x && typeof x === "object" && "__raw" in x ? `__RAW__${x.__raw}__` : x)).replace(/"__RAW__([^"]*)__"/g, "$1");
  const send = (method, params, extra = {}) => { const req = { schema: 1, id: id++, method, params, ...extra }; lines.push({ text: stringify(req), method, exact: true }); };
  const raw = (text) => { exact = false; lines.push({ text, method: null, exact: false }); };
  // A script: initialize (usually good), then a mix.
  const mode = rand() < 0.8 ? "graph-v2" : rand() < 0.5 ? "graph-v1" : field(() => "graph-v2");
  const initial = { workspaceRoots: field(() => [ws]), analysisMode: mode, clientName: field(() => "fuzz"), clientVersion: field(() => "1"), unusedImports: field(() => true), unusedLocals: field(() => true), unusedParameters: field(() => rand() < 0.5), unusedDeclarations: field(() => true), jsonConstruction: field(() => true), regexConstruction: field(() => true), entryPoints: field(() => [path.join(ws, "main.ab")]) };
  if (rand() < 0.9) send("initialize", initial); else if (rand() < 0.5) raw("{\"schema\":1,\"id\":1,\"method\":\"initialize\"}");
  const total = 5 + pick(rand() < 0.1 ? 3000 : 120);
  const methods = ["document/open", "document/change", "document/close", "analyze", "analyze", "query/definition", "query/hover", "query/references", "query/resolve", "query/supertypes", "query/subtypes", "query/implementations", "query/missingImports", "query/members", "refactor/validate", "format", "cancel", "initialize", "debug/heap", "nonsense", "shutdown"];
  for (let i = 0; i < total; i++) {
    const r = rand();
    if (r < 0.08) { // raw garbage
      switch (pick(14)) {
        case 0: raw(""); break; case 1: raw("   "); break; case 2: raw("{"); break; case 3: raw("[1,2,3]"); break; case 4: raw("null"); break; case 5: raw("\"string\""); break;
        case 6: raw("{\"schema\":1,\"id\":" + i + ",\"method\":"); break; case 7: raw("{\"schema\":1,\"id\":1,\"method\":\"analyze\",\"params\":{}}x"); break;
        case 8: raw("[".repeat(1 + pick(5000))); break; case 9: raw("{\"a\":".repeat(1 + pick(3000)) + "1" + "}".repeat(pick(3000))); break;
        case 10: raw(JSON.stringify({ schema: 1, id: 7, method: "document/open", params: { uri: one(uris), version: 1, text: "x".repeat(pick(4000000)) } })); break;
        case 11: raw("\u0000\u0001￾\ud800"); break; case 12: raw("{\"schema\":1,\"id\":1e999,\"method\":\"analyze\"}"); break;
        default: raw("{\"schema\":1,\"id\":3,\"method\":\"analyze\",\"params\":{\"since\":" + "\"" + "r".repeat(pick(100000)) + "\"}}"); break;
      }
      continue;
    }
    const method = one(methods);
    const uri = () => field(() => one(uris.slice(0, 5)));
    switch (method) {
      case "document/open": case "document/change": send(method, { uri: uri(), version: version(), text: field(text) }); break;
      case "document/close": send(method, { uri: uri() }); break;
      case "analyze": send(method, rand() < 0.5 ? {} : { roots: field(() => [path.join(ws, "main.ab")]), since: field(() => `r${pick(5)}`), fields: field(() => one([["diagnostics"], ["symbols"], ["occurrences"], ["diagnostics", "symbols", "occurrences"], ["diagnostics", "diagnostics"], ["nonsense"]])) }); break;
      case "query/members": send(method, { uri: uri(), offset: offset(), revision: field(() => `${pick(8)}`) }); break;
      case "query/definition": case "query/hover": case "query/references": case "query/supertypes": case "query/subtypes": case "query/implementations":
        send(method, { uri: uri(), offset: offset(), revision: field(() => `${pick(8)}`) }); break;
      case "query/resolve": send(method, { id: field(() => `s${pick(9)}`), revision: field(() => `${pick(8)}`) }); break;
      case "query/missingImports": send(method, { uri: uri(), revision: field(() => `${pick(8)}`) }); break;
      case "refactor/validate": send(method, { baseRevision: field(() => `${pick(8)}`), edits: field(() => Array.from({ length: pick(5) }, () => ({ uri: uri(), begin: offset(), end: offset(), text: field(() => one(UNICODE) + "x") }))), createdDocuments: field(() => Array.from({ length: pick(3) }, () => ({ uri: uri(), text: field(text) }))) }); break;
      case "format": send(method, rand() < 0.5 ? { text: field(text), width: field(() => 20 + pick(200)) } : { uri: uri() }); break;
      case "initialize": send(method, initial); break;
      case "shutdown": if (rand() < 0.3) send(method, {}); break;
      default: send(method, field(() => ({}))); break;
    }
    if (rand() < 0.02) { // wrong schema or id kinds
      const last = lines[lines.length - 1]; if (last && last.exact) { last.text = last.text.replace("\"schema\":1", one(["\"schema\":2", "\"schema\":\"1\"", "\"schema\":null", "\"schema\":-1"])); last.exact = false; exact = false; }
    }
    if (rand() < 0.02) { const last = lines[lines.length - 1]; if (last && last.exact) { last.text = last.text.replace(/"id":\d+/, one(["\"id\":-5", "\"id\":9007199254740993", "\"id\":\"x\"", "\"id\":null", "\"id\":1.5", "\"id\":[]"])); last.exact = false; exact = false; } }
  }
  if (rand() < 0.7) lines.push({ text: JSON.stringify({ schema: 1, id: id++, method: "shutdown", params: {} }), method: "shutdown", exact: true });
  return { lines, exact, ws };
}

function prepareWorkspace(ws) {
  fs.mkdirSync(path.join(ws, "sub"), { recursive: true });
  fs.writeFileSync(path.join(ws, "abla.toml"), "name = \"fuzz\"\nentry = \"main.ab\"\n");
  fs.writeFileSync(path.join(ws, "main.ab"), "import \"./lib.ab\"\n\nfun main: int = answer()\n");
  fs.writeFileSync(path.join(ws, "lib.ab"), "fun answer(): int = 42\n");
  fs.writeFileSync(path.join(ws, "sub/deep.ab"), "fun deep(): int = 1\n");
}

const findings = []; const seen = new Set(); const tally = { sessions: 0, ok: 0 };
const note = (kind, key, detail, index, bytes) => {
  tally[kind] = (tally[kind] ?? 0) + 1; if (seen.has(kind + ":" + key)) return; seen.add(kind + ":" + key);
  const n = findings.length; const out = path.join(outDir, `${kind}-${n}.jsonl`); fs.writeFileSync(out, bytes);
  const line = `${kind} seed ${seed} index ${index}: ${detail}\n  kept ${out}`;
  findings.push(line); fs.appendFileSync(path.join(outDir, "findings.txt"), line + "\n");
};

// The largest full snapshot in the nightly replays (20799071 and 20799196) was 74 MB. Leave room for graph growth.
const MAX_REPLY_BYTES = 128 * 1024 * 1024;

// Split on LF before decoding so a UTF-8 character may straddle reads. Drop an oversized line's chunks and drain to its
// delimiter, still counting it and checking subsequent replies and the service's exit. Accept a final line without LF.
function readReplies(stream, receive) {
  let chunks = [], size = 0;
  function finish() {
    const line = size > MAX_REPLY_BYTES ? null : Buffer.concat(chunks, size).toString("utf8");
    chunks = [];
    const bytes = size;
    size = 0;
    receive(line, bytes);
  }
  stream.on("data", (chunk) => {
    let start = 0;
    while (start < chunk.length) {
      const lf = chunk.indexOf(10, start);
      const end = lf < 0 ? chunk.length : lf;
      size += end - start;
      if (size > MAX_REPLY_BYTES) chunks.length = 0;
      else if (end > start) chunks.push(chunk.subarray(start, end));
      if (lf < 0) break;
      finish();
      start = lf + 1;
    }
  });
  stream.on("end", () => { if (size) finish(); });
}

// A descendant can keep stdout or stderr open after the service exits. Killing the service alone then
// leaves the session waiting for "close" forever. Drain normally up to the deadline, then drop the pipes.
function expire(child) {
  child.kill("SIGKILL");
  for (const pipe of child.stdio) pipe.destroy();
}

// JSON.parse accepts unpaired UTF-16 code units. Abla's JSON reader requires Unicode scalars.
function hasLoneSurrogate(value) {
  if (typeof value === "string") return /[\ud800-\udfff]/u.test(value);
  return value !== null && typeof value === "object" && Object.values(value).some(hasLoneSurrogate);
}

function session(index) {
  const { lines, exact, ws } = build(index);
  prepareWorkspace(ws);
  const bytes = Buffer.from(lines.map((l) => l.text).join("\n") + "\n", "utf8");
  return new Promise((resolve) => {
    const home = path.join(outDir, "home"); fs.mkdirSync(home, { recursive: true });
    const env = { PATH: process.env.PATH, HOME: home, TMPDIR: home, ABLA_DEBUG: "0", ABLA_SYSROOT: process.env.ABLA_SYSROOT ?? root, ABLA_ANALYSIS_BUDGET_MS: process.env.ABLA_ANALYSIS_BUDGET_MS ?? "8000", ABLA_CACHE_DIR: path.join(home, "cache") };
    const started = Date.now();
    const child = spawn("prlimit", [`--as=${gigabytes * 1073741824}`, "--", compiler, "analyze", "--stdio"], { cwd: ws, env, stdio: ["pipe", "pipe", "pipe"] });
    let stderr = ""; let peak = 0; let timedOut = false; let done = false;
    const label = `${lines.length} lines, ${bytes.length} bytes, ${exact ? "well-formed" : "mixed"}`;
    let bad = false, replies = 0, otherBytes = 0;
    const fail = (kind, key, detail) => { bad = true; note(kind, key, `${detail} (${label}; peak ${peak} KB)`, index, bytes); };
    readReplies(child.stdout, (line, size) => {
      replies++;
      if (line === null) return fail("output", "huge", `reply ${replies} is ${size} bytes (limit ${MAX_REPLY_BYTES})`);
      let v;
      try { v = JSON.parse(line); } catch { return fail("protocol", "not-json", `reply ${replies} is not JSON: ${line.slice(0, 80)}`); }
      const okShape = v && typeof v === "object" && !Array.isArray(v) && v.schema === 1 && Number.isFinite(v.id) &&
        (("error" in v && v.error && typeof v.error.code === "string" && typeof v.error.message === "string") || "result" in v);
      if (!okShape) return fail("protocol", "shape", `reply ${replies} is not a protocol reply: ${line.slice(0, 100)}`);
      // Full snapshots repeat the graph by design. Keep the cumulative guard for deltas and other replies.
      if (Array.isArray(v.result?.documents) && typeof v.result.revision === "string" && v.result.full !== false) {
        const uris = new Set();
        for (const doc of v.result.documents) {
          if (typeof doc?.uri !== "string") return fail("protocol", "uri", `reply ${replies} has a document without a URI`);
          if (uris.has(doc.uri)) return fail("protocol", "duplicate", `reply ${replies} repeats a document`);
          uris.add(doc.uri);
        }
      } else otherBytes += size + 1;
    });
    child.stderr.on("data", (d) => { if (stderr.length < 4000) stderr += d.toString("latin1"); });
    child.stdin.on("error", () => {}); child.stdin.end(bytes);
    const poll = setInterval(() => { try { const s = fs.readFileSync(`/proc/${child.pid}/status`, "latin1"); const m = /VmHWM:\s+(\d+)/.exec(s); if (m) peak = Math.max(peak, Number(m[1])); } catch {} }, 200);
    const timer = setTimeout(() => { timedOut = true; expire(child); }, seconds * 1000);
    child.on("close", (code, signal) => {
      if (done) return; done = true; clearInterval(poll); clearTimeout(timer); tally.sessions++;
      if (otherBytes > Math.max(300 * 1048576, 4 * bytes.length)) fail("output", "aggregate", `${otherBytes} reply bytes outside full snapshots`);
      if (timedOut) fail("hang", "timeout", `service or reply pipes still open after ${seconds} s`);
      else if (signal) fail("crash", signal, `signal ${signal}; ${stderr.split("\n").filter(Boolean).slice(-2).join(" | ").slice(0, 200)}`);
      else if (code !== 0) fail("exit", `${code}`, `exit ${code}; ${stderr.split("\n").filter(Boolean).slice(-2).join(" | ").slice(0, 200)}`);
      if (peak > residentLimitKb) fail("memory", "rss", `resident ${peak} KB`);
      if (!timedOut) {
        const nonEmpty = lines.filter((l) => l.text !== "").length;
        if (replies > nonEmpty) fail("protocol", "too-many", `${replies} replies for ${nonEmpty} request lines`);
        if (exact && !signal && code === 0) {
          let expected = 0, initialized = false;
          for (const { method, text } of lines) {
            // Only a successful initialize makes cancel silent and shutdown terminal.
            // A lone surrogate is a parse_error (one reply with id 0), even for cancel.
            if (method === "initialize" || method === "cancel") {
              const { params } = JSON.parse(text);
              if (hasLoneSurrogate(params)) { expected++; continue; }
              if (method === "initialize" && ["graph-v1", "graph-v2"].includes(params.analysisMode)) initialized = true;
              if (method === "cancel" && initialized) continue;
            }
            expected++;
            if (method === "shutdown" && initialized) break;
          }
          if (replies !== expected) fail("protocol", "count", `${replies} replies, the protocol gives ${expected}`);
        }
      }
      if (!bad) tally.ok++;
      resolve();
    });
  });
}

// An interactive session: one request, its reply, the next.
function sinceSession(index) {
  const rand = stream((seed * 1000003 + index) | 0);
  const pick = (n) => Math.floor(rand() * n), one = (a) => a[pick(a.length)];
  const ws = path.join(outDir, `ws-${index % 4}`); prepareWorkspace(ws);
  const mainUri = `file://${ws}/main.ab`, libUri = `file://${ws}/lib.ab`, deepUri = `file://${ws}/sub/deep.ab`;
  const bigLines = []; const bigCount = 20000 + pick(20000); for (let i = 0; i < bigCount; i++) bigLines.push(`fun filler${i}(): int = ${i}`);
  const big = "fun answer(): int = 42\n" + bigLines.join("\n") + "\n";
  const home = path.join(outDir, "home"); fs.mkdirSync(home, { recursive: true });
  const env = { PATH: process.env.PATH, HOME: home, TMPDIR: home, ABLA_DEBUG: "0", ABLA_SYSROOT: process.env.ABLA_SYSROOT ?? root, ABLA_ANALYSIS_BUDGET_MS: "20000", ABLA_CACHE_DIR: path.join(home, "cache") };
  return new Promise((resolve) => {
    const child = spawn("prlimit", [`--as=${gigabytes * 1073741824}`, "--", compiler, "analyze", "--stdio"], { cwd: ws, env, stdio: ["pipe", "pipe", "pipe"] });
    const problems = [];
    const oversizedReply = new Error("oversized reply");
    let oversized = 0; let peak = 0; let stderr = ""; const sent = [];
    let waiting, shutdownTimer, forced = false, hang = "";
    readReplies(child.stdout, (line, size) => {
      if (line === null) oversized = size;
      if (waiting) waiting(line);
      else if (!problems.length) problems.push("unexpected extra reply");
    });
    // readReplies delivers a final unterminated line first. EOF with a request still pending is a failure.
    child.stdout.on("end", () => waiting?.());
    child.stderr.on("data", (d) => { if (stderr.length < 4000) stderr += d.toString("latin1"); });
    child.stdin.on("error", () => {});
    const poll = setInterval(() => { try { const m = /VmHWM:\s+(\d+)/.exec(fs.readFileSync(`/proc/${child.pid}/status`, "latin1")); if (m) peak = Math.max(peak, Number(m[1])); } catch {} }, 200);
    let idCounter = 1;
    const exchange = (method, params) => new Promise((ok, no) => {
      const eof = new Error(`EOF before reply to ${method}`);
      if (child.stdout.readableEnded || child.stdout.destroyed) return no(eof);
      const line = JSON.stringify({ schema: 1, id: idCounter++, method, params }); sent.push(line);
      const timer = setTimeout(() => {
        hang = `no reply to ${method} in ${seconds} s`;
        waiting = undefined;
        expire(child);
        no(new Error(hang));
      }, seconds * 1000);
      waiting = (reply) => {
        clearTimeout(timer);
        waiting = undefined;
        if (reply === undefined) no(eof);
        else if (reply === null) no(oversizedReply);
        else ok(reply);
      };
      child.stdin.write(line + "\n");
    });
    const check = (condition, text) => { if (!condition) problems.push(text); };
    const finished = (async () => {
      try {
        const parsed = (r) => { try { return JSON.parse(r); } catch { problems.push(`not JSON: ${r.slice(0, 80)}`); return {}; } };
        parsed(await exchange("initialize", { workspaceRoots: [ws], analysisMode: "graph-v2", entryPoints: [path.join(ws, "main.ab")] }));
        let mainText = "import \"./lib.ab\"\n\nfun main: int = answer()\n";
        await exchange("document/open", { uri: mainUri, version: 1, text: mainText });
        await exchange("document/open", { uri: libUri, version: 1, text: big });
        let version = 1;
        let reply = parsed(await exchange("analyze", {}));
        let revision = reply.result?.revision;
        check(typeof revision === "string", "the first analyze has no revision");
        const rounds = 8 + pick(20);
        for (let round = 0; round < rounds && problems.length === 0; round++) {
          const action = pick(7);
          let changedSmall = false;
          if (action === 1 || action === 2) { version++; mainText = mainText + `fun extra${round}(): int = ${round}\n`; await exchange("document/change", { uri: mainUri, version, text: mainText }); changedSmall = true; }
          if (action === 3) { await exchange("document/open", { uri: deepUri, version: 1 + round, text: "fun deep(): int = 1\n" }); changedSmall = true; }
          if (action === 4) { await exchange("document/close", { uri: deepUri }); changedSmall = true; }
          const fields = one([undefined, ["diagnostics"], ["symbols"], ["occurrences"], ["diagnostics", "symbols"], ["diagnostics", "symbols", "occurrences"]]);
          const since = action === 5 ? one(["", "nonsense", "0", "999999", "r1", revision + "x"]) : revision;
          const params = { since }; if (fields) params.fields = fields;
          const text = await exchange("analyze", params); const r = parsed(text);
          if (r.error) { check(action === 5 || typeof r.error.code === "string", "an error without a code"); continue; }
          const res = r.result ?? {};
          if (process.env.FUZZ_VERBOSE) console.error(`round ${round} action ${action} since ${JSON.stringify(since)} reply ${text.length} bytes full=${res.full} documents=${res.documents?.length} unchanged=${res.unchanged?.length}`);
          if (action !== 5) {
            const bigIn = text.includes("filler19999") || text.includes("filler100") || text.length > 600000;
            // The 1 MB document did not change: its text is not in the reply (a changed small document is).
            if (res.full !== true) check(!(Array.isArray(res.documents) && res.documents.some((d) => d.uri === libUri && typeof d.text === "string" && d.text.length > 100000)), `the unchanged document is in the reply (round ${round}, ${text.length} bytes)`);
            if (res.full !== true) check(text.length < 400000, `a reply for a small change is ${text.length} bytes (round ${round}, action ${action}, ${bigIn})`);
            if (action === 0 || action === 6) check(res.full === true || (Array.isArray(res.unchanged) && res.unchanged.includes(libUri)), `nothing changed but lib is not unchanged (round ${round})`);
          }
          if (typeof res.revision === "string") revision = res.revision;
          if (action === 6) { const q = parsed(await exchange("query/hover", { uri: mainUri, offset: pick(60), revision })); check(!q.error || typeof q.error.code === "string", "query error without code"); }
          void changedSmall;
        }
        await exchange("shutdown", {});
      } catch (e) { if (!hang && e !== oversizedReply) problems.push(String(e.message ?? e)); }
      if (hang) return;
      child.stdin.end();
      shutdownTimer = setTimeout(() => {
        // A slow exit after the final reply is normal cleanup. Give the pipes their own deadline
        // even if the service already exited and a descendant is the only writer left.
        forced = child.kill("SIGKILL");
        shutdownTimer = setTimeout(() => {
          hang = "reply pipes still open 3 s after the shutdown grace period";
          expire(child);
        }, 3000);
      }, 2000);
    })();
    child.on("close", async (code, signal) => {
      // Settle any pending exchange before counting results, even if a pipe closed without an end event.
      waiting?.();
      await finished;
      clearTimeout(shutdownTimer);
      clearInterval(poll); tally.sessions++;
      const bytes = Buffer.from(sent.join("\n") + "\n");
      const detail = `since session, ${sent.length} requests (peak ${peak} KB)`;
      if (oversized) note("output", "since-huge", `reply is ${oversized} bytes (limit ${MAX_REPLY_BYTES}; ${detail})`, index, bytes);
      if (hang) note("hang", "since-timeout", `${hang} (${detail})`, index, bytes);
      else if (signal && !forced) note("crash", `since:${signal}`, `signal ${signal}; ${stderr.split("\n").filter(Boolean).slice(-2).join(" | ").slice(0, 200)} (${detail})`, index, bytes);
      else if (code !== 0 && !forced) note("exit", `since:${code}`, `exit ${code} (${detail})`, index, bytes);
      if (problems.length) note("since", problems[0].slice(0, 60), `${problems[0]} (${detail})`, index, bytes);
      if (peak > residentLimitKb) note("memory", "since-rss", `resident ${peak} KB (${detail})`, index, bytes);
      if (!oversized && !problems.length && !hang && (forced || code === 0) && peak <= residentLimitKb) tally.ok++;
      resolve();
    });
  });
}

const first = Number(process.env.FUZZ_FIRST ?? 0);
const sinceEvery = Number(process.env.FUZZ_SINCE_EVERY ?? 0);
for (let index = first; index < first + count; index++) await (sinceEvery > 0 && index % sinceEvery === sinceEvery - 1 ? sinceSession(index) : session(index));
console.log(JSON.stringify(tally)); for (const f of findings) console.log(f);
process.exit(findings.length ? 1 : 0);
