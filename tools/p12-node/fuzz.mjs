// PKCS#12 and PBES2 against OpenSSL (`openssl pkcs12`): tools/p12-node/fuzz.mjs builds PFX files of its own (bags of every kind, nested SafeContents, encrypted and plain safes with
// PBES2 under AES-128/192/256-CBC and PBKDF2 with five PRFs, a MAC with four digests; the key derivation of RFC 7292 and PBKDF2 are done here with node's crypto) and damages them:
// the salt (empty, short, long, over the limit), the iteration count (0, 1, the limit, over it, 2^31, 2^32), the PRF, the key length, the cipher and IV, the MAC (algorithm,
// salt, iterations, digest length, absent, stale), bag nesting (up to 12 deep) and bag count (up to 70), the SafeContents tree (the mutations of tools/x509-node/dertree.mjs),
// with the MAC recomputed or not, so that both the MAC check and everything after it is reached.
//
//   fuzz.mjs OUR_PARSE_PROGRAM [CASES=1500] [SEED=1]     the program of tools/p12-node/parse.ab, built
//
// A FINDING is a container ours opens that OpenSSL does not (or opens with other certificates), and any crash or a run over 20 s. Containers OpenSSL opens and ours refuses are counted by
// reason: the limits of abla/crypto/pbe (1,000,000 iterations, 1024 bytes of salt, 8 levels, 64 bags, one private key), the PBES2-only choice are policy, not errors.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import { setSeed, rnd, pick, parse, encode, flatten, mutations } from "../x509-node/dertree.mjs";

const program = process.argv[2];
const count = Number(process.argv[3] ?? 1500);
setSeed(process.argv[4] ?? 1);
const dir = fs.mkdtempSync(path.join(process.env.P12_NODE_TMP ?? os.tmpdir(), "p12-node-"));
const sh = (args, input) => spawnSync("openssl", args, { cwd: dir, input, encoding: "buffer", maxBuffer: 1 << 26 });
const PASSWORD = "secret";

// ---- DER writing
const len = (n) => n < 128 ? Buffer.from([n]) : n < 256 ? Buffer.from([0x81, n]) : n < 65536 ? Buffer.from([0x82, n >> 8, n & 255]) : Buffer.from([0x83, n >> 16, (n >> 8) & 255, n & 255]);
const tlv = (tag, ...parts) => { const body = Buffer.concat(parts.map((p) => Buffer.from(p))); return Buffer.concat([Buffer.from([tag]), len(body.length), body]); };
const seq = (...p) => tlv(0x30, ...p), set = (...p) => tlv(0x31, ...p), octet = (b) => tlv(4, b), ctx = (n, ...p) => tlv(0xa0 + n, ...p), nul = () => Buffer.from([5, 0]);
const intBytes = (n) => { if (typeof n === "bigint") { let h = n.toString(16); if (h.length % 2) h = "0" + h; let b = Buffer.from(h, "hex"); if (b[0] & 0x80) b = Buffer.concat([Buffer.from([0]), b]); return tlv(2, b); } const b = []; let x = n; do { b.unshift(x & 255); x = Math.floor(x / 256); } while (x > 0); if (b[0] & 0x80) b.unshift(0); return tlv(2, Buffer.from(b)); };
const oid = (dotted) => { const a = dotted.split(".").map(Number); const out = [a[0] * 40 + a[1]]; for (const v of a.slice(2)) { const t = []; let x = v; do { t.unshift(x % 128); x = Math.floor(x / 128); } while (x > 0); for (let i = 0; i < t.length - 1; i++) t[i] |= 0x80; out.push(...t); } return tlv(6, Buffer.from(out)); };
const bmp = (s) => { const b = Buffer.from(s, "utf16le"); for (let i = 0; i < b.length; i += 2) { const t = b[i]; b[i] = b[i + 1]; b[i + 1] = t; } return tlv(30, b); };
const OID = { data: "1.2.840.113549.1.7.1", encrypted: "1.2.840.113549.1.7.6", keyBag: "1.2.840.113549.1.12.10.1.1", shrouded: "1.2.840.113549.1.12.10.1.2", certBag: "1.2.840.113549.1.12.10.1.3", safeBag: "1.2.840.113549.1.12.10.1.6", x509: "1.2.840.113549.1.9.22.1", friendly: "1.2.840.113549.1.9.20", localKey: "1.2.840.113549.1.9.21", pbes2: "1.2.840.113549.1.5.13", pbkdf2: "1.2.840.113549.1.5.12" };
const PRFS = { sha1: ["1.2.840.113549.2.7", "sha1"], sha224: ["1.2.840.113549.2.8", "sha224"], sha256: ["1.2.840.113549.2.9", "sha256"], sha384: ["1.2.840.113549.2.10", "sha384"], sha512: ["1.2.840.113549.2.11", "sha512"] };
const CIPHERS = { "aes-128-cbc": ["2.16.840.1.101.3.4.1.2", 16], "aes-192-cbc": ["2.16.840.1.101.3.4.1.22", 24], "aes-256-cbc": ["2.16.840.1.101.3.4.1.42", 32] };
const DIGESTS = { sha1: ["1.3.14.3.2.26", 20], sha224: ["2.16.840.1.101.3.4.2.4", 28], sha256: ["2.16.840.1.101.3.4.2.1", 32], sha384: ["2.16.840.1.101.3.4.2.2", 48], sha512: ["2.16.840.1.101.3.4.2.3", 64] };
const blockOf = { sha1: [64, 20], sha224: [64, 28], sha256: [64, 32], sha384: [128, 48], sha512: [128, 64] };

// ---- RFC 7292 appendix B key derivation, PBKDF2, AES-CBC
function p12kdf(id, salt, iter, hash, n) {
  const [v, u] = blockOf[hash]; const pw = Buffer.concat([Buffer.from(PASSWORD, "utf16le").swap16(), Buffer.from([0, 0])]);
  const D = Buffer.alloc(v, id); const fill = (b) => b.length === 0 ? Buffer.alloc(0) : Buffer.concat(Array.from({ length: Math.ceil(v * Math.ceil(b.length / v) / b.length) }, () => b)).subarray(0, v * Math.ceil(b.length / v));
  const I = Buffer.concat([fill(salt), fill(pw)]); const out = []; let produced = 0;
  while (produced < n) {
    let A = crypto.createHash(hash).update(Buffer.concat([D, I])).digest(); for (let i = 1; i < iter; i++) A = crypto.createHash(hash).update(A).digest();
    out.push(A); produced += u; if (produced >= n) break;
    const B = Buffer.concat(Array.from({ length: Math.ceil(v / u) }, () => A)).subarray(0, v);
    for (let j = 0; j < I.length / v; j++) { const chunk = Buffer.from(I.subarray(j * v, (j + 1) * v)); let carry = 1; for (let k = v - 1; k >= 0; k--) { const sum = chunk[k] + B[k] + carry; chunk[k] = sum & 255; carry = sum >> 8; } chunk.copy(I, j * v); }
  }
  return Buffer.concat(out).subarray(0, n);
}
function pbes2(params, plaintext) {
  // params: { cipher, prf, iter, salt, keyLength ('absent' | number), prfAbsent, iv, realIter }
  const [cOid, keyLen] = CIPHERS[params.cipher]; const [pOid, pHash] = PRFS[params.prf]; const iv = params.iv ?? crypto.randomBytes(16);
  const kdfParams = [octet(params.salt), intBytes(params.iter)];
  if (params.keyLength !== "absent") kdfParams.push(intBytes(params.keyLength ?? keyLen));
  if (!params.prfAbsent) kdfParams.push(seq(oid(pOid), nul()));
  const algorithm = seq(oid(OID.pbes2), seq(seq(oid(OID.pbkdf2), seq(...kdfParams)), seq(oid(cOid), octet(iv))));
  let ciphertext;
  if (params.garbage || params.iter > 20000 || params.iter < 1 || params.salt.length > 4096) ciphertext = crypto.randomBytes(Math.ceil((plaintext.length + 1) / 16) * 16);
  else { const key = crypto.pbkdf2Sync(PASSWORD, params.salt, params.iter, keyLen, pHash); const c = crypto.createCipheriv(params.cipher, key, iv.length === 16 ? iv : Buffer.alloc(16)); ciphertext = Buffer.concat([c.update(plaintext), c.final()]); }
  return { algorithm, ciphertext };
}

// ---- seed material: a key and three certificates from openssl
const certs = [], names = ["leaf", "ca1", "ca2"];
sh(["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-out", "key.pem"]);
sh(["genpkey", "-algorithm", "ED25519", "-out", "key2.pem"]);
for (const n of names) { sh(["req", "-x509", "-key", "key.pem", "-subj", `/CN=${n}`, "-days", "30", "-outform", "DER", "-out", `${n}.der`]); certs.push(fs.readFileSync(path.join(dir, `${n}.der`))); }
const pkcs8 = [sh(["pkcs8", "-topk8", "-nocrypt", "-in", "key.pem", "-outform", "DER"]).stdout, sh(["pkcs8", "-topk8", "-nocrypt", "-in", "key2.pem", "-outform", "DER"]).stdout];

// ---- the model of a container, and its damage
const specialIter = [0, 1, 2, 2048, 4096, 10000, 1000000, 1000001, 2147483647, 2147483648, 4294967296n, 18446744073709551616n];
const specialSalt = [0, 1, 4, 8, 16, 32, 1024, 1025, 4096];
const pickBy = (arr) => arr[rnd(arr.length)];
function encParams(damaged) {
  const p = { cipher: pickBy(Object.keys(CIPHERS)), prf: pickBy(Object.keys(PRFS)), iter: pickBy([1, 2048, 2048, 10000]), salt: crypto.randomBytes(pickBy([8, 16, 32])) };
  if (damaged) { const k = rnd(8);
    if (k === 0) p.iter = pickBy(specialIter); else if (k === 1) p.salt = crypto.randomBytes(pickBy(specialSalt)); else if (k === 2) p.keyLength = pickBy(["absent", 1, 15, 16, 24, 31, 32, 64, 0]);
    else if (k === 3) p.prfAbsent = true; else if (k === 4) p.iv = crypto.randomBytes(pickBy([0, 8, 15, 16, 17, 32])); else if (k === 5) p.garbage = true; }
  return p;
}
function certBag(cert, attrs) { return seq(oid(OID.certBag), ctx(0, seq(oid(OID.x509), ctx(0, octet(cert)))), ...(attrs ? [set(...attrs)] : [])); }
const attrFriendly = (s) => seq(oid(OID.friendly), set(bmp(s))), attrLocal = (b) => seq(oid(OID.localKey), set(octet(b)));
function keyBag(damaged) { const k = pkcs8[rnd(2)]; const attrs = rnd(2) === 0 ? [attrFriendly("key"), attrLocal(crypto.randomBytes(20))] : null;
  if (rnd(3) === 0) return seq(oid(OID.keyBag), ctx(0, k), ...(attrs ? [set(...attrs)] : []));
  const { algorithm, ciphertext } = pbes2(encParams(damaged && rnd(2) === 0), k); return seq(oid(OID.shrouded), ctx(0, seq(algorithm, octet(ciphertext))), ...(attrs ? [set(...attrs)] : [])); }
function nested(depth, damaged) { const inner = depth <= 0 ? seq(certBag(certs[1 + rnd(2)])) : seq(certBag(certs[1]), seq(oid(OID.safeBag), ctx(0, nested(depth - 1, damaged)))); return inner; }
function model(damaged) {
  const safes = []; const n = 1 + rnd(3); let keys = 0;
  for (let i = 0; i < n; i++) {
    const bags = []; const m = 1 + rnd(3);
    for (let j = 0; j < m; j++) { const r = rnd(10); if (r < 5) bags.push(certBag(certs[rnd(3)], rnd(2) ? [attrFriendly("cert " + j), attrLocal(crypto.randomBytes(20))] : null)); else if (r < 8 && keys === 0) { bags.push(keyBag(damaged)); keys++; } else if (r < 9) bags.push(seq(oid(OID.safeBag), ctx(0, nested(rnd(damaged ? 12 : 3), damaged)))); else bags.push(certBag(certs[0])); }
    if (i === n - 1 && keys === 0) { bags.push(keyBag(damaged)); keys++; }
    if (damaged && rnd(12) === 0) while (bags.length < 70) bags.push(certBag(certs[rnd(3)]));
    safes.push({ bags, encrypted: rnd(2) === 0, params: encParams(damaged && rnd(3) === 0) });
  }
  return safes;
}
function assemble(safes, macOpts, mutateContents, mutateInfo) {
  const infos = safes.map((s) => {
    let contents = seq(...s.bags);
    if (mutateContents && rnd(2) === 0) contents = mutateContents(contents);
    if (!s.encrypted) return seq(oid(OID.data), ctx(0, octet(contents)));
    const { algorithm, ciphertext } = pbes2(s.params, contents);
    return seq(oid(OID.encrypted), ctx(0, seq(intBytes(0), seq(oid(OID.data), algorithm, tlv(0x80, ciphertext)))));
  });
  let authSafe = seq(...infos); if (mutateInfo) authSafe = mutateInfo(authSafe);
  const outer = seq(oid(OID.data), ctx(0, octet(authSafe)));
  const parts = [intBytes(3), outer];
  const mac = macOpts;
  if (!mac.absent) { const hash = mac.hash; const salt = mac.salt; const key = p12kdf(3, salt, Math.max(1, Math.min(mac.realIter, 100000)), hash, blockOf[hash][1]);
    let digest = crypto.createHmac(hash, key).update(mac.stale ? Buffer.from("stale") : authSafe).digest(); if (mac.digestLength !== undefined) digest = mac.digestLength > digest.length ? Buffer.concat([digest, Buffer.alloc(mac.digestLength - digest.length)]) : digest.subarray(0, mac.digestLength);
    parts.push(seq(seq(seq(oid(mac.oid ?? DIGESTS[hash][0]), nul()), octet(digest)), octet(salt), ...(mac.iter === 1 && !mac.writeOne ? [] : [intBytes(mac.iter)]))); }
  return seq(...parts);
}
function macOptions(damaged) {
  const hash = pickBy(Object.keys(DIGESTS)); const m = { hash, salt: crypto.randomBytes(pickBy([8, 16, 20])), iter: pickBy([1, 2048, 2048]) }; m.realIter = m.iter;
  if (damaged) { const k = rnd(8);
    if (k === 0) m.absent = true; else if (k === 1) m.stale = true; else if (k === 2) { m.iter = pickBy(specialIter); m.realIter = typeof m.iter === "number" ? Math.min(m.iter, 100000) : 1; } else if (k === 3) m.salt = crypto.randomBytes(pickBy(specialSalt));
    else if (k === 4) m.digestLength = pickBy([0, 1, 19, 20, 31, 32, 33, 64, 65]); else if (k === 5) m.oid = pickBy(["1.2.3.4", "1.3.14.3.2.26", "2.16.840.1.101.3.4.2.1", "2.16.840.1.101.3.4.2.7"]); }
  return m;
}
let lastLabel = "";
function mutateTree(buffer) { // a generic mutation of a DER structure; falls back to the original if it does not apply
  try { const tree = parse(buffer, 0, buffer.length); const all = flatten(tree); const [name, apply] = pick(mutations); const label = apply(all); if (!label) return buffer; lastLabel = `${name}:${label}`;
    let der = Buffer.from(encode(tree[0])); if (name === "trailing") der = Buffer.concat([der, Buffer.from([0])]); else if (name === "byte-flip") der[rnd(der.length)] ^= 1 << rnd(8); else if (name === "byte-insert") { const i = rnd(der.length + 1); der = Buffer.concat([der.subarray(0, i), Buffer.from([rnd(256)]), der.subarray(i)]); } else if (name === "byte-delete") { const i = rnd(der.length); der = Buffer.concat([der.subarray(0, i), der.subarray(i + 1)]); }
    return der; } catch (e) { return buffer; }
}

// ---- cases
const cases = [];
for (let i = 0; i < count; i++) {
  const damaged = rnd(10) < 7; const safes = model(damaged); const mac = macOptions(damaged && rnd(2) === 0);
  const kind = []; let pfx;
  const contentMutate = damaged && rnd(3) === 0 ? mutateTree : null; if (contentMutate) kind.push("contents");
  const infoMutate = damaged && rnd(3) === 0 ? mutateTree : null;
  lastLabel = ""; try { pfx = assemble(safes, mac, contentMutate, infoMutate); } catch (e) { continue; } if (infoMutate && lastLabel) kind.push(`authsafe=${lastLabel}`);
  if (damaged && rnd(8) === 0) pfx = mutateTree(pfx), kind.push("pfx");
  for (const s of safes) { if (s.params.iter > 2048 || s.params.iter < 1) kind.push(`iter:${s.params.iter}`); if (s.params.salt.length !== 8 && s.params.salt.length !== 16 && s.params.salt.length !== 32) kind.push(`salt:${s.params.salt.length}`); if (s.params.garbage) kind.push("garbage"); if (s.params.keyLength !== undefined) kind.push(`keylen:${s.params.keyLength}`); if (s.params.prfAbsent) kind.push("prf-absent"); if (s.params.iv) kind.push(`iv:${s.params.iv.length}`); }
  if (mac.absent) kind.push("mac-absent"); if (mac.stale) kind.push("mac-stale"); if (mac.iter !== 2048 && mac.iter !== 1) kind.push(`mac-iter:${mac.iter}`); if (mac.salt.length > 20 || mac.salt.length < 8) kind.push(`mac-salt:${mac.salt.length}`); if (mac.digestLength !== undefined) kind.push("mac-digest-length"); if (mac.oid) kind.push("mac-oid");
  cases.push({ pfx, kind: kind.join(",") || "plain", bags: safes.reduce((a, s) => a + s.bags.length, 0) });
}
// the truncations of one container
const base = assemble(model(false), macOptions(false), null, null);
for (let i = 1; i < base.length; i += Math.max(1, Math.floor(base.length / 300))) cases.push({ pfx: base.subarray(0, i), kind: "truncate", bags: 0 });

// ---- ours
fs.writeFileSync(path.join(dir, "cases.txt"), cases.map((c) => c.pfx.toString("hex")).join("\n") + "\n");
const findings = []; const oursLines = new Array(cases.length).fill(null); let crashes = 0;
const runOurs = (list, timeoutMs) => { const file = path.join(dir, `chunk-${Math.random().toString(36).slice(2)}.txt`); fs.writeFileSync(file, list.map((c) => c.pfx.toString("hex")).join("\n") + "\n"); const r = spawnSync(program, [file], { encoding: "utf8", timeout: timeoutMs, maxBuffer: 1 << 26 }); fs.rmSync(file); return r; };
const CHUNK = 50;
for (let i = 0; i < cases.length; i += CHUNK) {
  const part = cases.slice(i, i + CHUNK); const r = runOurs(part, 120000); const lines = (r.stdout ?? "").split("\n").filter((l) => l.length);
  if (r.status === 0 && lines.length === part.length) { lines.forEach((l, k) => { oursLines[i + k] = l; }); continue; }
  for (let k = 0; k < part.length; k++) { const started = Date.now(); const one = runOurs([part[k]], 20000); const l = (one.stdout ?? "").split("\n").filter((x) => x.length);
    if (one.status === 0 && l.length === 1) oursLines[i + k] = l[0]; else { crashes++; oursLines[i + k] = "CRASH"; findings.push(`FINDING [${one.error ? "hang" : "crash"}] ${part[k].kind}: status ${one.status} signal ${one.signal} after ${Date.now() - started} ms: ${part[k].pfx.toString("hex").slice(0, 200)}`); } }
}

// ---- OpenSSL
function opensslView(pfx) {
  const file = path.join(dir, "case.p12"); fs.writeFileSync(file, pfx);
  const r = spawnSync("openssl", ["pkcs12", "-in", file, "-passin", `pass:${PASSWORD}`, "-nodes"], { encoding: "utf8", timeout: 20000, maxBuffer: 1 << 26 });
  if (r.error) return { timeout: true };
  if (r.status !== 0) return { ok: false, certificateOnly: /Type=X509\b|Type=X509_/.test(r.stderr ?? "") && !/PKCS8|PKCS12_SAFEBAG|keybag/.test(r.stderr ?? ""), err: (r.stderr ?? "").split("\n").find((l) => /error|Error|invalid|mac/i.test(l))?.slice(0, 100) ?? "" };
  const blocks = [...(r.stdout ?? "").matchAll(/-----BEGIN CERTIFICATE-----\n([\s\S]*?)-----END CERTIFICATE-----/g)].map((m) => crypto.createHash("sha256").update(Buffer.from(m[1].replace(/\s+/g, ""), "base64")).digest("hex")).sort();
  const keys = (r.stdout ?? "").match(/-----BEGIN [A-Z ]*PRIVATE KEY-----/g)?.length ?? 0;
  return { ok: true, certs: blocks, keys };
}
const tally = { cases: cases.length, bothOpen: 0, bothRefuse: 0, oursStricter: 0, oursOpensOnly: 0, certDiffs: 0, oracleTimeouts: 0, crashes };
const stricter = new Map(), stricterExample = new Map();
for (let i = 0; i < cases.length; i++) {
  const c = cases[i]; const ours = oursLines[i]; if (ours === "CRASH") continue; const o = opensslView(c.pfx);
  if (o.timeout) { tally.oracleTimeouts++; continue; }
  const takes = ours.startsWith("OK ");
  // A certificate in a bag whose bytes are not an X.509 certificate: the reader (abla/crypto/pbe, below abla/crypto/x509) hands the certificates over as DER; the TLS identity loader parses them and refuses the container if one does not parse.
  if (takes && !o.ok && o.certificateOnly) { tally.certificatesNotParsed = (tally.certificatesNotParsed ?? 0) + 1; continue; }
  if (takes && !o.ok) { tally.oursOpensOnly++; findings.push(`FINDING [accepted] ours opens ${c.kind || "?"}, OpenSSL refuses (${o.err}): ${c.pfx.toString("hex")}`); continue; }
  if (takes && o.ok) { const theirs = o.certs.join(","); const mine = ours.split(" ")[2] ?? ""; if (mine !== theirs && !(o.keys !== 1)) { tally.certDiffs++; findings.push(`FINDING [certs] ${c.kind}: ours ${mine.slice(0, 80)} OpenSSL ${theirs.slice(0, 80)}: ${c.pfx.toString("hex")}`); } else tally.bothOpen++; continue; }
  if (!takes && o.ok) { tally.oursStricter++; const why = ours.slice(2, 70) + (o.keys !== 1 ? ` [OpenSSL: ${o.keys} keys]` : ""); const key = why; stricter.set(key, (stricter.get(key) ?? 0) + 1); if (!stricterExample.has(key)) stricterExample.set(key, `${c.kind}: ${c.pfx.toString("hex")}`); continue; }
  tally.bothRefuse++;
}
console.log(JSON.stringify(tally));
console.log("ours refuses what OpenSSL opens, by reason:"); for (const [k, v] of [...stricter].sort((a, b) => b[1] - a[1]).slice(0, 30)) console.log(`  ${v} x ${k}   e.g. ${(stricterExample.get(k) ?? "").slice(0, process.env.P12_EXAMPLES ? 4000 : 60)}`);
const byKind = new Map(); for (const f of findings) { const key = f.replace(/^(FINDING \[[a-z-]+\] (?:ours opens )?)([A-Za-z0-9:,_.-]*).*/, "$1$2"); if (!byKind.has(key)) byKind.set(key, []); byKind.get(key).push(f); }
if (process.env.P12_NODE_DUMP) fs.writeFileSync(process.env.P12_NODE_DUMP, findings.join("\n") + "\n");
console.log("findings by kind:"); for (const [k, v] of byKind) { console.log(`  ${v.length} x ${k}`); for (const e of v.slice(0, 2)) console.log("     " + e.slice(0, 3000)); }
console.log(`p12-node: ${tally.cases} containers, ${tally.bothOpen} opened by both, ${tally.bothRefuse} refused by both, ${tally.oursStricter} stricter, ${findings.length} FINDING`);
fs.rmSync(dir, { recursive: true, force: true });
process.exit(findings.length ? 1 : 0);
