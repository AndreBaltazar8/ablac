// abla/compression/gzip against node:zlib (zlib itself): what each makes of the same gzip files.
//
//   differential.mjs OUR_DIFF_PROGRAM      the program of tools/gzip-node/diff.ab, built
//
// The files: gzip made by zlib at every level, strategy, window size and memory level over several kinds of data; damaged copies of small ones (every bit flipped in turn, every
// truncation, bytes appended, a second member, header fields and flags of every kind, a wrong CRC or length); deflate streams written by hand that break each rule of RFC 1951 (a
// block type of 3, a stored block whose length and its complement differ, a distance before the start or past the window, a distance or length symbol that does not exist, a code that is
// over-subscribed or not complete, HLIT and HDIST past their limits, a repeat with nothing to repeat, no end-of-block code); and output limits below, at and above the true size. For
// each file node says what zlib.gunzipSync does (data or an error). Ours accepting what zlib refuses, or giving other data, is a FINDING; ours refusing what zlib takes counts as stricter
// (ours takes exactly one member and nothing after it, zlib takes any number and ignores trailing bytes). The streaming reader must agree with the whole-buffer decoder at 1, 7 and 4096 bytes
// of input at a time. Our encoder's output (at several search limits, on random and repetitive data of many sizes) must be taken by zlib and give the input back. A decompression bomb
// (512 MiB of zeros in 0.5 MiB) is read with the output only counted, and again with a limit of 8 MiB, with the peak resident memory of the program measured.
import zlib from "node:zlib";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";

const dir = fs.mkdtempSync(path.join(process.env.GZIP_NODE_TMP ?? os.tmpdir(), "gzip-node-"));
const sha = (b) => crypto.createHash("sha256").update(b).digest("hex");
let seed = 20261202n;
const rnd = (n) => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number((seed >> 33n) % BigInt(n)); };
const bytes = (n) => Buffer.from(Array.from({ length: n }, () => rnd(256)));
const text = (n) => { const words = ["alpha", "beta", "gamma", "delta", "{\"id\":", "\"name\"", "true", "null", "\n", " ", ",", "12345"]; let s = ""; while (s.length < n) s += words[rnd(words.length)]; return Buffer.from(s.slice(0, n)); };
const crcTable = (() => { const t = new Uint32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; } return t; })();
const crc32 = (b) => { let c = 0xffffffff; for (const x of b) c = crcTable[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
const u32le = (n) => { const b = Buffer.alloc(4); b.writeUInt32LE(n >>> 0); return b; };
const header = (flags = 0, extra = Buffer.alloc(0)) => Buffer.concat([Buffer.from([0x1f, 0x8b, 8, flags, 0, 0, 0, 0, 0, 255]), extra]);
const wrap = (deflated, content) => Buffer.concat([header(), deflated, u32le(crc32(content)), u32le(content.length)]);

const cases = []; // {name, buf, limit, group, expectOurs?}
const add = (group, name, buf, limit = 2 ** 31) => cases.push({ group, name: `${group}-${name}`.replace(/[^A-Za-z0-9_.-]/g, "_"), buf, limit });
// ---- valid streams made by zlib
const kinds = { empty: Buffer.alloc(0), one: Buffer.from("a"), text1k: text(1000), text100k: text(100000), random1k: bytes(1000), random100k: bytes(100000), zeros1m: Buffer.alloc(1 << 20), runs: Buffer.from("ab".repeat(40000)), bytes256: Buffer.from(Array.from({ length: 256 * 40 }, (_, i) => i & 255)) };
for (const [k, data] of Object.entries(kinds)) {
  for (let level = 0; level <= 9; level++) add("zlib", `${k}-l${level}`, zlib.gzipSync(data, { level }));
  for (const [sn, strategy] of [["filtered", zlib.constants.Z_FILTERED], ["huffman", zlib.constants.Z_HUFFMAN_ONLY], ["rle", zlib.constants.Z_RLE], ["fixed", zlib.constants.Z_FIXED]]) add("zlib", `${k}-${sn}`, zlib.gzipSync(data, { strategy }));
  for (const windowBits of [9, 10, 12, 15]) for (const memLevel of [1, 5, 9]) add("zlib", `${k}-w${windowBits}m${memLevel}`, zlib.gzipSync(data, { windowBits, memLevel }));
  add("zlib", `${k}-sync-flush-only`, zlib.gzipSync(data, { finishFlush: zlib.constants.Z_SYNC_FLUSH }));
}
// ---- damaged copies of small streams
const bases = { fixed: zlib.gzipSync(Buffer.from("hello hello hello hello"), { strategy: zlib.constants.Z_FIXED }), dynamic: zlib.gzipSync(text(300), { level: 9 }), stored: zlib.gzipSync(bytes(40), { level: 0 }), tiny: zlib.gzipSync(Buffer.from("a")), empty: zlib.gzipSync(Buffer.alloc(0)), rle: zlib.gzipSync(Buffer.alloc(200, 0x61), { strategy: zlib.constants.Z_RLE }) };
for (const [bn, b] of Object.entries(bases)) {
  for (let bit = 0; bit < b.length * 8; bit++) { const c = Buffer.from(b); c[bit >> 3] ^= 1 << (bit & 7); add("flip", `${bn}-${bit}`, c); }
  for (let len = 0; len < b.length; len++) add("cut", `${bn}-${len}`, b.subarray(0, len));
  for (const tail of [[0], [0, 0], [1, 2, 3], [0x1f], [0x1f, 0x8b], [0x1f, 0x8b, 8], [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255], [0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48]]) add("tail", `${bn}-${tail.join("_")}`, Buffer.concat([b, Buffer.from(tail)]));
  add("tail", `${bn}-second-member`, Buffer.concat([b, b]));
  add("tail", `${bn}-three-members`, Buffer.concat([b, b, b]));
  add("tail", `${bn}-zero-pad`, Buffer.concat([b, Buffer.alloc(512)]));
  for (const delta of [1, -1, 256, 0x80000000]) { const c = Buffer.from(b); c.writeUInt32LE((c.readUInt32LE(c.length - 4) + delta) >>> 0, c.length - 4); add("trailer", `${bn}-isize${delta}`, c); const d = Buffer.from(b); d.writeUInt32LE((d.readUInt32LE(d.length - 8) ^ (delta & 0xffff || 1)) >>> 0, d.length - 8); add("trailer", `${bn}-crc${delta}`, d); }
}
// ---- headers
const payload = zlib.deflateRawSync(Buffer.from("header test"));
const body = (hdr, trailerContent = Buffer.from("header test")) => Buffer.concat([hdr, payload, u32le(crc32(trailerContent)), u32le(trailerContent.length)]);
const h = (flags, extra) => header(flags, extra);
add("header", "plain", body(h(0)));
add("header", "ftext", body(h(1)));
add("header", "fextra", body(h(4, Buffer.concat([Buffer.from([5, 0]), Buffer.from("abcde")]))));
add("header", "fextra-empty", body(h(4, Buffer.from([0, 0]))));
add("header", "fextra-short", body(h(4, Buffer.from([200, 0, 1, 2]))));
add("header", "fextra-65535", body(h(4, Buffer.concat([Buffer.from([255, 255]), Buffer.alloc(65535, 1)]))));
add("header", "fname", body(h(8, Buffer.from("name.txt\0"))));
add("header", "fname-unterminated", body(h(8, Buffer.from("name.txt"))));
add("header", "fname-long", body(h(8, Buffer.concat([Buffer.alloc(100000, 0x61), Buffer.from([0])]))));
add("header", "fcomment", body(h(16, Buffer.from("a comment\0"))));
add("header", "fname-fcomment-fextra", body(h(4 | 8 | 16, Buffer.concat([Buffer.from([2, 0, 1, 2]), Buffer.from("n\0"), Buffer.from("c\0")]))));
const withCrc = (flagsBase, extra, good) => { const head = Buffer.concat([Buffer.from([0x1f, 0x8b, 8, flagsBase | 2, 0, 0, 0, 0, 0, 255]), extra]); const c = crc32(head) & 0xffff; const hc = Buffer.alloc(2); hc.writeUInt16LE(good ? c : c ^ 1); return Buffer.concat([head, hc]); };
add("header", "fhcrc-good", body(withCrc(0, Buffer.alloc(0), true)));
add("header", "fhcrc-bad", body(withCrc(0, Buffer.alloc(0), false)));
add("header", "fhcrc-good-with-name", body(withCrc(8, Buffer.from("n\0"), true)));
add("header", "fhcrc-bad-with-name", body(withCrc(8, Buffer.from("n\0"), false)));
for (const flag of [0x20, 0x40, 0x80, 0xe0]) add("header", `reserved-flag-${flag}`, body(h(flag)));
for (const method of [0, 7, 9, 255]) { const hd = Buffer.from(header()); hd[2] = method; add("header", `method-${method}`, body(hd)); }
for (const [bi, v] of [[0, 0x1e], [0, 0x00], [1, 0x8a], [1, 0x00]]) { const hd = Buffer.from(header()); hd[bi] = v; add("header", `magic-${bi}-${v}`, body(hd)); }
for (const [bi, v] of [[4, 1], [5, 2], [8, 2], [8, 4], [9, 0], [9, 3], [9, 255]]) { const hd = Buffer.from(header()); hd[bi] = v; add("header", `field-${bi}-${v}`, body(hd)); }
// ---- deflate written by hand
class Bits {
  constructor() { this.out = []; this.cur = 0; this.n = 0; }
  put(v, count) { for (let i = 0; i < count; i++) { this.cur |= ((v >> i) & 1) << this.n; if (++this.n === 8) { this.out.push(this.cur); this.cur = 0; this.n = 0; } } return this; }
  code(code, len) { for (let i = len - 1; i >= 0; i--) this.put((code >> i) & 1, 1); return this; }
  done() { if (this.n) this.out.push(this.cur); return Buffer.from(this.out); }
}
const canon = (lengths) => { const count = new Array(16).fill(0); for (const l of lengths) count[l]++; count[0] = 0; const next = new Array(16).fill(0); let code = 0; for (let b = 1; b <= 15; b++) { code = (code + count[b - 1]) << 1; next[b] = code; } return lengths.map((l) => (l ? { code: next[l]++, len: l } : null)); };
const fixedLit = () => { const l = []; for (let i = 0; i < 288; i++) l.push(i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8); return l; };
const lenBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258], lenExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
const distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577], distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
// symbols: ["lit", byte] | ["match", length, distance] | ["raw", litlenSymbol, extraValue, extraBits, distSymbol, distExtraValue, distExtraBits] | ["eob"]
function emit(bits, lit, dist, symbols) {
  for (const s of symbols) {
    if (s[0] === "lit") bits.code(lit[s[1]].code, lit[s[1]].len);
    else if (s[0] === "eob") bits.code(lit[256].code, lit[256].len);
    else if (s[0] === "match") { const li = lenBase.findLastIndex((b) => b <= s[1]); bits.code(lit[257 + li].code, lit[257 + li].len).put(s[1] - lenBase[li], lenExtra[li]); const di = distBase.findLastIndex((b) => b <= s[2]); bits.code(dist[di].code, dist[di].len).put(s[2] - distBase[di], distExtra[di]); }
    else if (s[0] === "raw") { bits.code(lit[s[1]].code, lit[s[1]].len).put(s[2], s[3]); if (s[4] !== undefined) { bits.code(dist[s[4]].code, dist[s[4]].len).put(s[5] ?? 0, s[6] ?? 0); } }
  }
}
const fixedBlock = (symbols, final = true, distLens = new Array(30).fill(5)) => { const b = new Bits(); b.put(final ? 1 : 0, 1).put(1, 2); emit(b, canon(fixedLit()), canon(new Array(32).fill(5)), symbols); return b; };
// A dynamic block with the code-length code of 16 symbols (0 to 15) of length 4: its length list is written one symbol a length.
function dynamicBlock(litLens, distLens, symbols, o = {}) {
  const b = new Bits(); b.put(o.final === false ? 0 : 1, 1).put(2, 2);
  const hlit = o.hlit ?? litLens.length - 257, hdist = o.hdist ?? distLens.length - 1;
  b.put(hlit, 5).put(hdist, 5).put(15, 4);
  const clOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
  const clLens = o.clLens ?? new Array(19).fill(0).map((_, s) => (s <= 15 ? 4 : 0));
  for (const s of clOrder) b.put(clLens[s], 3);
  const cl = canon(clLens);
  for (const l of o.lengthSymbols ?? [...litLens, ...distLens]) { if (typeof l === "number") b.code(cl[l].code, cl[l].len); else { b.code(cl[l[0]].code, cl[l[0]].len).put(l[1], l[2]); } }
  emit(b, canon(litLens), canon(distLens), symbols);
  return b;
}
const crafted = (name, bits, content = null, group = "crafted") => add(group, name, content ? wrap(bits.done(), content) : Buffer.concat([header(), bits.done(), u32le(0), u32le(0)]));
const lit288 = fixedLit();
crafted("fixed-hello", fixedBlock([["lit", 104], ["lit", 105], ["eob"]]), Buffer.from("hi"));
crafted("fixed-match", fixedBlock([["lit", 97], ["match", 10, 1], ["eob"]]), Buffer.alloc(11, 97));
crafted("fixed-match-258", fixedBlock([["lit", 97], ["match", 258, 1], ["eob"]]), Buffer.alloc(259, 97));
crafted("btype3", new Bits().put(1, 1).put(3, 2).put(0, 20));
crafted("btype3-nonfinal", new Bits().put(0, 1).put(3, 2).put(0, 20));
crafted("stored-ok", new Bits().put(1, 1).put(0, 2).put(0, 5).put(3, 16).put(0xfffc, 16).put(0x61, 8).put(0x62, 8).put(0x63, 8), Buffer.from("abc"));
crafted("stored-nlen-wrong", new Bits().put(1, 1).put(0, 2).put(0, 5).put(3, 16).put(0xfffd, 16).put(0x61, 8).put(0x62, 8).put(0x63, 8));
crafted("stored-len-too-long", new Bits().put(1, 1).put(0, 2).put(0, 5).put(100, 16).put((~100) & 0xffff, 16).put(0x61, 8));
crafted("stored-empty", new Bits().put(1, 1).put(0, 2).put(0, 5).put(0, 16).put(0xffff, 16), Buffer.alloc(0));
crafted("stored-padding-bits-set", new Bits().put(1, 1).put(0, 2).put(0x1f, 5).put(1, 16).put(0xfffe, 16).put(0x61, 8), Buffer.from("a"));
crafted("fixed-distance-before-start", fixedBlock([["lit", 97], ["match", 4, 5], ["eob"]]));
crafted("fixed-distance-at-start-0", fixedBlock([["match", 3, 1], ["eob"]]));
crafted("fixed-distance-32768-ok", (() => { const b = new Bits(); b.put(1, 1).put(1, 2); const l = canon(lit288), d = canon(new Array(32).fill(5)); const syms = []; for (let i = 0; i < 32768; i++) syms.push(["lit", i & 255]); emit(b, l, d, syms); emit(b, l, d, [["match", 3, 32768], ["eob"]]); return b; })(), Buffer.concat([Buffer.from(Array.from({ length: 32768 }, (_, i) => i & 255)), Buffer.from(Array.from({ length: 3 }, (_, i) => i & 255))]));
crafted("fixed-distance-symbol-30", fixedBlock([["lit", 97], ["raw", 257, 0, 0, 30, 0, 13], ["eob"]]));
crafted("fixed-distance-symbol-31", fixedBlock([["lit", 97], ["raw", 257, 0, 0, 31, 0, 13], ["eob"]]));
crafted("fixed-length-symbol-286", fixedBlock([["lit", 97], ["raw", 286, 0, 0, 0, 0, 0], ["eob"]]));
crafted("fixed-length-symbol-287", fixedBlock([["lit", 97], ["raw", 287, 0, 0, 0, 0, 0], ["eob"]]));
crafted("fixed-no-eob", fixedBlock([["lit", 97]]));
crafted("fixed-two-blocks", (() => { const b = fixedBlock([["lit", 97], ["eob"]], false); const l = canon(lit288), d = canon(new Array(32).fill(5)); b.put(1, 1).put(1, 2); emit(b, l, d, [["lit", 98], ["eob"]]); return b; })(), Buffer.from("ab"));
crafted("fixed-nonfinal-then-nothing", fixedBlock([["lit", 97], ["eob"]], false));
const litLens = (over = {}) => { const l = new Array(286).fill(0); l[97] = 2; l[98] = 2; l[256] = 2; l[257] = 2; for (const [k, v] of Object.entries(over)) l[Number(k)] = v; return l; };
const distLens1 = (over = {}) => { const l = new Array(30).fill(0); l[0] = 1; l[1] = 1; for (const [k, v] of Object.entries(over)) l[Number(k)] = v; return l; };
crafted("dyn-ok", dynamicBlock(litLens(), distLens1(), [["lit", 97], ["lit", 98], ["match", 3, 1], ["eob"]]), Buffer.from("abbbb".slice(0, 0) + "ab" + "bbb"));
crafted("dyn-no-eob-code", dynamicBlock(litLens({ 256: 0, 98: 3, 97: 3, 257: 3 }), distLens1(), [["lit", 97]]));
crafted("dyn-lit-oversubscribed", dynamicBlock(litLens({ 100: 2, 101: 2 }), distLens1(), [["lit", 97], ["eob"]]));
crafted("dyn-lit-incomplete", dynamicBlock(litLens({ 257: 0 }), distLens1(), [["lit", 97], ["eob"]]));
crafted("dyn-lit-single-code", dynamicBlock((() => { const l = new Array(257).fill(0); l[256] = 1; return l; })(), distLens1({ 1: 0 }), [["eob"]]), Buffer.alloc(0));
crafted("dyn-dist-oversubscribed", dynamicBlock(litLens(), distLens1({ 2: 1 }), [["lit", 97], ["eob"]]));
crafted("dyn-dist-incomplete", dynamicBlock(litLens(), distLens1({ 1: 0, 0: 2 }), [["lit", 97], ["eob"]]));
crafted("dyn-dist-single-code-len1", dynamicBlock(litLens(), distLens1({ 1: 0 }), [["lit", 97], ["match", 3, 1], ["eob"]]), Buffer.alloc(4, 97));
crafted("dyn-dist-single-code-len2", dynamicBlock(litLens(), distLens1({ 0: 2, 1: 0 }), [["lit", 97], ["eob"]]));
crafted("dyn-dist-empty-unused", dynamicBlock(litLens(), new Array(1).fill(0), [["lit", 97], ["eob"]]), Buffer.from("a"));
crafted("dyn-dist-empty-used", dynamicBlock(litLens(), new Array(1).fill(0), [["lit", 97], ["raw", 257, 0, 0], ["eob"]]));
crafted("dyn-hlit-287", dynamicBlock(new Array(288).fill(0).map((_, i) => (i === 97 || i === 256 ? 1 : 0)), distLens1(), [["lit", 97], ["eob"]], { hlit: 30 }));
crafted("dyn-hlit-288", dynamicBlock(new Array(288).fill(0).map((_, i) => (i === 97 || i === 256 ? 1 : 0)), distLens1(), [["lit", 97], ["eob"]], { hlit: 31 }));
crafted("dyn-hdist-31", dynamicBlock(litLens(), new Array(31).fill(0).map((_, i) => (i < 2 ? 1 : 0)), [["lit", 97], ["eob"]]));
crafted("dyn-hdist-32", dynamicBlock(litLens(), new Array(32).fill(0).map((_, i) => (i < 2 ? 1 : 0)), [["lit", 97], ["eob"]]));
crafted("dyn-hdist-30", dynamicBlock(litLens(), new Array(30).fill(0).map((_, i) => (i < 2 ? 1 : 0)), [["lit", 97], ["eob"]]), Buffer.from("a"));
crafted("dyn-repeat-16-first", dynamicBlock(litLens(), distLens1(), [["lit", 97], ["eob"]], { lengthSymbols: [[16, 0, 2], ...litLens().slice(1), ...distLens1()] , clLens: new Array(19).fill(0).map((_, s) => (s <= 13 ? 4 : s === 16 ? 3 : 0)) }));
crafted("dyn-repeat-too-long", dynamicBlock(litLens(), distLens1(), [["lit", 97], ["eob"]], { lengthSymbols: [...litLens(), ...distLens1().slice(0, 29), [18, 127, 7]], clLens: new Array(19).fill(0).map((_, s) => (s <= 13 ? 4 : s === 18 ? 3 : 0)) }));
crafted("dyn-clcl-oversubscribed", dynamicBlock(litLens(), distLens1(), [["lit", 97], ["eob"]], { clLens: new Array(19).fill(0).map((_, s) => (s <= 2 ? 1 : s === 3 ? 4 : 0)) }));
crafted("dyn-clcl-incomplete", dynamicBlock(litLens(), distLens1(), [["lit", 97], ["eob"]], { clLens: new Array(19).fill(0).map((_, s) => (s <= 7 ? 4 : 0)) }));
crafted("dyn-clcl-all-zero", (() => { const b = new Bits(); b.put(1, 1).put(2, 2).put(0, 5).put(0, 5).put(0, 4); for (let i = 0; i < 4; i++) b.put(0, 3); return b; })());
crafted("dyn-match-258", dynamicBlock(litLens({ 285: 0, 257: 2 }), distLens1(), [["lit", 97], ["match", 3, 1], ["eob"]]), Buffer.alloc(4, 97));
// ---- limits at the true size
for (const [k, data] of [["text1k", kinds.text1k], ["zeros1m", kinds.zeros1m], ["random1k", kinds.random1k], ["empty", kinds.empty], ["one", kinds.one]]) {
  const g = zlib.gzipSync(data);
  for (const limit of [0, 1, data.length - 1, data.length, data.length + 1, data.length * 2, 4096, 65535, 65536, 65537, 1 << 20]) if (limit >= 0) add("limit", `${k}-${limit}`, g, limit);
}
// ---- the files, the lists, and what zlib makes of each
function expectZlib(buf) { try { const out = zlib.gunzipSync(buf); return { ok: true, size: out.length, sha: sha(out) }; } catch (e) { return { ok: false, why: e.code || e.message }; } }
const names = new Set(); for (const c of cases) { if (names.has(c.name)) c.name += "_" + names.size; names.add(c.name); }
const writeCase = (c) => fs.writeFileSync(path.join(dir, c.name), c.buf);
for (const c of cases) writeCase(c);
const listFile = (subset) => subset.map((c) => `${c.name} ${c.limit}`).join("\n") + "\n";
fs.writeFileSync(path.join(dir, "list.txt"), listFile(cases));
function run(mode, arg, subset) {
  const d2 = fs.mkdtempSync(path.join(dir, "sub-")); for (const c of subset) fs.symlinkSync(path.join(dir, c.name), path.join(d2, c.name)); fs.writeFileSync(path.join(d2, "list.txt"), listFile(subset));
  const r = spawnSync(process.argv[2], [d2, mode, ...(arg === undefined ? [] : [String(arg)])], { encoding: "utf8", maxBuffer: 1 << 30, timeout: 600000 });
  const out = new Map(); for (const line of r.stdout.split("\n")) { if (!line) continue; const i = line.indexOf(" "); out.set(line.slice(0, i), line.slice(i + 1)); }
  if (r.status !== 0 || out.size !== subset.length) console.log(`diff program (${mode}): status ${r.status}, ${out.size} of ${subset.length} lines; ${String(r.stderr).slice(0, 300)}`);
  return out;
}
const whole = run("whole", undefined, cases);
let findings = 0, stricter = 0, same = 0, bad = 0; const lines = []; const tally = {};
for (const c of cases) {
  const ours = whole.get(c.name) ?? "(no line)"; const node = expectZlib(c.buf);
  const trueSize = node.ok ? node.size : -1;
  let verdict = "same", note = "";
  const oursOk = ours.startsWith("ok "), [, osize, osha] = oursOk ? ours.split(" ") : [];
  if (c.group === "limit") { // ours must obey the limit exactly where the data is valid
    const expect = c.limit >= trueSize ? "ok" : "limit";
    const got = oursOk ? "ok" : ours.replace("error ", "");
    if (got !== expect || (oursOk && (Number(osize) !== trueSize || osha !== node.sha))) { verdict = "FINDING"; note = `limit ${c.limit}, size ${trueSize}: expected ${expect}, ours ${ours}`; }
  } else if (oursOk && !node.ok) { verdict = "FINDING"; note = `ours takes it, zlib: ${node.why}`; }
  else if (oursOk && node.ok && (Number(osize) !== node.size || osha !== node.sha)) { verdict = "FINDING"; note = `other data: ours ${osize}, zlib ${node.size}`; }
  else if (!oursOk && node.ok) { verdict = "stricter"; note = `ours ${ours}`; }
  tally[c.group] ??= { same: 0, stricter: 0, FINDING: 0 }; tally[c.group][verdict]++;
  if (process.env.GZIP_NODE_VERBOSE && (c.group === "crafted" || c.group === "header" || c.group === "tail")) lines.push(`${verdict.padEnd(8)} [${c.group}] ${c.name}: zlib ${node.ok ? "ok " + node.size : node.why} | ours ${ours.split(" ").slice(0, 2).join(" ")}`);
  if (verdict === "FINDING") { findings++; lines.push(`FINDING [${c.group}] ${c.name}: ${note}`); } else if (verdict === "stricter") stricter++; else same++;
}
// the streaming reader agrees with the whole-buffer decoder
const small = cases.filter((c) => c.buf.length <= 3000);
for (const [piece, subset] of [[1, small], [7, cases.filter((c) => c.buf.length <= 150000)], [4096, cases]]) {
  const out = run("piece", piece, subset); let differing = 0;
  for (const c of subset) { if (out.get(c.name) !== whole.get(c.name)) { differing++; if (differing <= 8) lines.push(`FINDING [stream ${piece}] ${c.name}: pieces of ${piece} give "${out.get(c.name)}", the whole buffer "${whole.get(c.name)}"`); } }
  findings += differing; console.log(`streaming ${piece} bytes at a time over ${subset.length} files: ${differing} differ from the whole-buffer decoder`);
}
// our encoder, read by zlib
let encoded = 0, encodedBad = 0;
{
  const inputs = [];
  for (const n of [0, 1, 2, 3, 100, 255, 256, 257, 4095, 4096, 4097, 32767, 32768, 32769, 65535, 65536, 65537, 70000, 200000]) { inputs.push(["random", n, bytes(n)]); inputs.push(["zeros", n, Buffer.alloc(n)]); inputs.push(["text", n, text(n)]); inputs.push(["runs", n, Buffer.from("abc".repeat(Math.ceil(n / 3)).slice(0, n))]); }
  for (const [k, n, b] of inputs) fs.writeFileSync(path.join(dir, `enc-${k}-${n}`), b);
  const encDir = fs.mkdtempSync(path.join(dir, "enc-")); for (const [k, n] of inputs) fs.symlinkSync(path.join(dir, `enc-${k}-${n}`), path.join(encDir, `enc-${k}-${n}`));
  fs.writeFileSync(path.join(encDir, "list.txt"), inputs.map(([k, n]) => `enc-${k}-${n} 0`).join("\n") + "\n");
  for (const searchLimit of [1, 16, 128, 4096]) {
    const r = spawnSync(process.argv[2], [encDir, "compress", String(searchLimit)], { encoding: "utf8", maxBuffer: 1 << 30, timeout: 600000 });
    for (const line of r.stdout.split("\n")) {
      if (!line) continue; const [name, , hex] = line.split(" "); const original = fs.readFileSync(path.join(dir, name)); const gz = Buffer.from(hex ?? "", "hex"); encoded++;
      let problem = ""; try { const back = zlib.gunzipSync(gz); if (!back.equals(original)) problem = "zlib reads other data"; } catch (e) { problem = "zlib: " + (e.code || e.message); }
      if (problem) { encodedBad++; findings++; if (encodedBad <= 8) lines.push(`FINDING [encoder] ${name} (search ${searchLimit}): ${problem}`); }
    }
  }
}
console.log(`our encoder: ${encoded} streams (4 search limits), ${encodedBad} that zlib refuses or reads differently`);
// a decompression bomb: memory and time
{
  const bomb = zlib.gzipSync(Buffer.alloc(512 << 20), { level: 9 }); const bombDir = fs.mkdtempSync(path.join(dir, "bomb-"));
  fs.writeFileSync(path.join(bombDir, "bomb.gz"), bomb); fs.writeFileSync(path.join(bombDir, "list.txt"), "bomb.gz 1099511627776\n");
  const measure = (list, mode) => new Promise((resolve) => {
    fs.writeFileSync(path.join(bombDir, "list.txt"), list); const started = Date.now(); const child = spawn(process.argv[2], [bombDir, mode], { stdio: ["ignore", "pipe", "inherit"] }); let out = "", peak = 0;
    const timer = setInterval(() => { try { const m = /VmHWM:\s+(\d+)/.exec(fs.readFileSync(`/proc/${child.pid}/status`, "utf8")); if (m) peak = Math.max(peak, Number(m[1])); } catch (e) {} }, 50);
    child.stdout.on("data", (d) => { out += d; });
    child.on("exit", () => { clearInterval(timer); resolve({ out: out.trim(), peakKiB: peak, ms: Date.now() - started }); });
  });
  const full = await measure("bomb.gz 1099511627776\n", "count");
  const limited = await measure("bomb.gz 8388608\n", "count");
  console.log(`bomb ${bomb.length} bytes -> 512 MiB: counted: ${full.out} in ${full.ms} ms, peak ${full.peakKiB} KiB; limit 8 MiB: ${limited.out} in ${limited.ms} ms, peak ${limited.peakKiB} KiB`);
  if (!/count 536870912/.test(full.out)) { findings++; lines.push(`FINDING [bomb] the full bomb read as "${full.out}"`); }
  if (!/error limit/.test(limited.out)) { findings++; lines.push(`FINDING [bomb] the 8 MiB limit did not stop the bomb: "${limited.out}"`); }
  if (limited.peakKiB > 262144) { findings++; lines.push(`FINDING [bomb] a limit of 8 MiB took ${limited.peakKiB} KiB of memory`); }
  if (full.peakKiB > 262144) { findings++; lines.push(`FINDING [bomb] reading 512 MiB as a stream took ${full.peakKiB} KiB of memory`); }
}
for (const l of lines) console.log(l);
console.log(JSON.stringify(tally));
console.log(`gzip-node: ${cases.length} files: ${same} same, ${stricter} stricter, ${findings} FINDING`);
fs.rmSync(dir, { recursive: true, force: true });
process.exit(findings > 0 ? 1 : 0);
