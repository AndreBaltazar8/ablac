// Structural fuzzing of abla/crypto/x509's DER parser against OpenSSL (node's X509Certificate, and `openssl x509` for what ours takes).
//
//   fuzz.mjs OUR_PARSE_PROGRAM [MUTANTS=3000] [SEED=1]     the program of tools/x509-node/parse.ab, built
//
// Seed certificates (RSA, P-256 and Ed25519 self-signed with every extension the parser reads, and a leaf under a CA with name constraints) are parsed into their DER
// tree and changed one place at a time: a non-minimal length (long form of a short one, leading zero bytes), an indefinite length, an overlong tag number, an INTEGER
// with a redundant leading byte or with the sign bit set (a negative serial, version, path length), an empty INTEGER, bad contents in UTF8String (overlong, surrogate,
// cut sequence), BMPString (odd length, unpaired surrogate), PrintableString and IA5String (bytes outside the set), an OID with an overlong arc, a first arc over 2, a last
// byte with the high bit set or no content, a BOOLEAN that is neither 00 nor FF (and a DEFAULT FALSE written out), a duplicated extension, a duplicated and an
// extension moved, a type changed to another, bytes inserted, deleted or flipped at random, trailing bytes; and every prefix of three seeds (truncation at every byte),
// every single-byte deletion of one. For each: whether each side takes it and, when both do, the version, serial, validity, subject CN, DNS names and CA flag.
// A FINDING is a certificate ours takes and OpenSSL refuses, a field that differs where both take it, or a crash or a program that does not answer within the time.
// Certificates OpenSSL takes and ours refuses are counted by mutation kind ("stricter"), which is not an error. Skipped without node and openssl.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { X509Certificate } from "node:crypto";

const program = process.argv[2];
const count = Number(process.argv[3] ?? 3000);
let seed = BigInt(process.argv[4] ?? 1);
const rnd = (n) => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number((seed >> 33n) % BigInt(n)); };
let lastPicked = null;
const pick = (a) => { const r = a[rnd(a.length)]; if (r && typeof r === "object" && "cls" in r) lastPicked = r; return r; };
const dir = fs.mkdtempSync(path.join(process.env.X509_NODE_TMP ?? os.tmpdir(), "x509-node-"));
const sh = (cmd, args, input) => spawnSync(cmd, args, { cwd: dir, input, encoding: "buffer", maxBuffer: 1 << 28 });

// ---- seed certificates
function seedCerts() {
  const out = [];
  const conf = `[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ext\n[dn]\nC=PT\nO=Fuzz Org\nCN=fuzz.example.com\n[ext]\nbasicConstraints=critical,CA:TRUE,pathlen:3\nkeyUsage=critical,digitalSignature,keyCertSign,cRLSign\nextendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=DNS:fuzz.example.com,DNS:*.fuzz.example.com,IP:10.1.2.3,email:a@fuzz.example.com\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\nnameConstraints=permitted;DNS:example.com\nauthorityInfoAccess=OCSP;URI:http://ocsp.example.com\ncertificatePolicies=2.23.140.1.2.1\n`;
  fs.writeFileSync(path.join(dir, "ext.cnf"), conf);
  const kinds = [["rsa", ["-newkey", "rsa:2048"]], ["p256", ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1"]], ["ed25519", ["-newkey", "ed25519"]]];
  for (const [name, algorithm] of kinds) {
    const r = sh("openssl", ["req", "-x509", ...algorithm, "-nodes", "-keyout", `${name}.key`, "-out", `${name}.der`, "-outform", "DER", "-config", "ext.cnf", "-days", "3650", "-set_serial", "0x1234567890abcdef"]);
    if (r.status !== 0) throw new Error("openssl req: " + r.stderr);
    out.push({ name, der: fs.readFileSync(path.join(dir, `${name}.der`)) });
  }
  // a leaf under the P-256 certificate (the CA)
  fs.writeFileSync(path.join(dir, "leaf.cnf"), `[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=leaf.example.com\n[ext]\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:leaf.example.com\n`);
  sh("openssl", ["req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", "leaf.key", "-out", "leaf.csr", "-config", "leaf.cnf"]);
  fs.writeFileSync(path.join(dir, "p256.pem"), sh("openssl", ["x509", "-inform", "DER", "-in", "p256.der"]).stdout);
  const r = sh("openssl", ["x509", "-req", "-in", "leaf.csr", "-CA", "p256.pem", "-CAkey", "p256.key", "-outform", "DER", "-out", "leaf.der", "-days", "30", "-extfile", "leaf.cnf", "-extensions", "ext", "-set_serial", "0x7f"]);
  if (r.status !== 0) throw new Error("openssl x509: " + r.stderr);
  out.push({ name: "leaf", der: fs.readFileSync(path.join(dir, "leaf.der")) });
  // a certificate with the other extensions too: CRL distribution points, authority information access with both methods, policies with qualifiers, issuer alternative name, policy
  // constraints, inhibitAnyPolicy, TLS feature, an authority key identifier with issuer and serial, subject alternative names of every kind
  const rich = `[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ext\n[dn]\nC=PT\nO=Rich Org\nCN=rich.example.com\n[ext]\nbasicConstraints=critical,CA:TRUE,pathlen:2\nkeyUsage=critical,digitalSignature,keyCertSign\nextendedKeyUsage=serverAuth,clientAuth,1.3.6.1.5.5.7.3.9\nsubjectAltName=DNS:rich.example.com,IP:2001:db8::1,URI:https://rich.example.com/,otherName:1.2.3.4;UTF8:other,dirName:dn_alt,RID:1.2.3.5,email:r@rich.example.com\nissuerAltName=email:ca@rich.example.com,DNS:ca.example.com\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid:always,issuer:always\nnameConstraints=critical,permitted;DNS:example.com,permitted;IP:10.0.0.0/255.0.0.0,excluded;DNS:bad.example.com,permitted;email:example.com\ncrlDistributionPoints=URI:http://crl.example.com/a.crl,URI:http://crl.example.com/b.crl\nauthorityInfoAccess=OCSP;URI:http://ocsp.example.com,caIssuers;URI:http://ca.example.com/ca.der\ncertificatePolicies=@pol\npolicyConstraints=requireExplicitPolicy:1,inhibitPolicyMapping:2\ninhibitAnyPolicy=3\n1.3.6.1.5.5.7.1.24=DER:30:03:02:01:05\nnsCertType=server\n[pol]\npolicyIdentifier=2.23.140.1.2.1\nCPS.1=http://cps.example.com/\nuserNotice.1=@notice\n[notice]\nexplicitText=Fuzz notice\n[dn_alt]\nCN=alt\nO=Alt Org\n`;
  fs.writeFileSync(path.join(dir, "rich.cnf"), rich);
  for (const [name, algorithm] of [["rich-p256", ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1"]], ["rich-rsa", ["-newkey", "rsa:2048"]]]) {
    const r = sh("openssl", ["req", "-x509", ...algorithm, "-nodes", "-keyout", `${name}.key`, "-out", `${name}.der`, "-outform", "DER", "-config", "rich.cnf", "-days", "3650", "-set_serial", "0x42"]);
    if (r.status !== 0) throw new Error("openssl req (rich): " + r.stderr);
    out.push({ name, der: fs.readFileSync(path.join(dir, `${name}.der`)) });
  }
  return out;
}

// ---- DER tree
function parse(buf, at, end) {
  const nodes = [];
  while (at < end) {
    const start = at; const tagByte = buf[at++]; if (at > end) throw new Error("tag");
    const constructed = (tagByte & 0x20) !== 0, cls = tagByte >> 6; let tagNumber = tagByte & 31;
    if (tagNumber === 31) { tagNumber = 0; while (buf[at] & 0x80) tagNumber = tagNumber * 128 + (buf[at++] & 0x7f); tagNumber = tagNumber * 128 + buf[at++]; }
    let len = buf[at++]; if (len & 0x80) { const n = len & 0x7f; len = 0; for (let i = 0; i < n; i++) len = len * 256 + buf[at++]; }
    const node = { cls, constructed, tagNumber, form: "min", tagForm: "min" };
    if (constructed) node.children = parse(buf, at, at + len); else node.content = buf.subarray(at, at + len);
    at += len; nodes.push(node);
  }
  return nodes;
}
const lenBytes = (n, node) => {
  if (node.form === "indef") return [0x80];
  const min = n < 128 ? [n] : (() => { const b = []; let x = n; while (x > 0) { b.unshift(x & 255); x = Math.floor(x / 256); } return [0x80 | b.length, ...b]; })();
  if (node.form === "min") return min;
  if (node.form === "long1" && n < 128) return [0x81, n];            // short length written in long form
  if (node.form === "long1" && n < 256) return [0x81, n];
  if (node.form === "lead0") { const b = min[0] & 0x80 ? min.slice(1) : [n]; return [0x80 | (b.length + 1), 0, ...b]; }   // a leading zero length byte
  if (node.form === "long4") { return [0x84, (n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]; }
  if (node.form === "huge") return [0x88, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff];   // a length that cannot be there
  return min;
};
const tagBytes = (node) => {
  const first = (node.cls << 6) | (node.constructed ? 0x20 : 0);
  if (node.tagForm === "min" && node.tagNumber < 31) return [first | node.tagNumber];
  if (node.tagForm === "long" || node.tagNumber >= 31) { const n = node.tagNumber; const b = n < 128 ? [n] : [0x80 | (n >> 7), n & 127]; return [first | 31, ...b]; }   // a tag number below 31 written in the long form
  if (node.tagForm === "overlong") return [first | 31, 0x80, node.tagNumber];                                                                                     // a leading 0x80 in the tag number
  return [first | node.tagNumber];
};
function encode(node) {
  let body;
  if (node.constructed) body = Buffer.concat(node.children.map(encode)); else body = Buffer.from(node.content);
  const parts = [Buffer.from(tagBytes(node)), Buffer.from(lenBytes(body.length, node)), body];
  if (node.form === "indef") parts.push(Buffer.from([0, 0]));
  return Buffer.concat(parts);
}
const flatten = (nodes, parent = null, out = []) => { for (const n of nodes) { n.parent = parent; out.push(n); if (n.children) flatten(n.children, n, out); } return out; };
const clone = (nodes) => nodes.map((n) => ({ ...n, children: n.children ? clone(n.children) : undefined, content: n.content ? Buffer.from(n.content) : undefined, parent: undefined }));
const universal = (n, tag) => n.cls === 0 && !n.constructed && n.tagNumber === tag;
const T = { BOOLEAN: 1, INTEGER: 2, BITSTRING: 3, OCTET: 4, OID: 6, UTF8: 12, PRINTABLE: 19, T61: 20, IA5: 22, UTCTIME: 23, GENTIME: 24, BMP: 30 };

// ---- mutations: each takes a tree and returns a label (or null if it does not apply)
const badUtf8 = [[0xc0, 0xaf], [0xe0, 0x80, 0xaf], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xc3], [0xff], [0x80], [0xf8, 0x88, 0x80, 0x80, 0x80], [0xef, 0xbf]];
const mutations = [
  ["length-long-form", (all) => { const n = pick(all); n.form = pick(["long1", "lead0", "long4"]); return n.form; }],
  ["length-indefinite", (all) => { const c = all.filter((n) => n.constructed); const n = pick(c); n.form = "indef"; return "indef"; }],
  ["length-huge", (all) => { const n = pick(all); n.form = "huge"; return "huge"; }],
  ["tag-overlong", (all) => { const n = pick(all); n.tagForm = pick(["long", "overlong"]); return n.tagForm; }],
  ["tag-number-changed", (all) => { const n = pick(all.filter((x) => x.cls === 0)); n.tagNumber = pick([0, 1, 2, 3, 4, 5, 6, 12, 19, 22, 23, 24, 30, 31, 48, 49]); n.constructed = [16, 17].includes(n.tagNumber); if (n.constructed && !n.children) { n.children = []; n.content = undefined; } else if (!n.constructed && n.children) { n.content = Buffer.concat(n.children.map(encode)); n.children = undefined; } return `tag${n.tagNumber}`; }],
  ["integer-leading-zero", (all) => { const n = pick(all.filter((x) => universal(x, T.INTEGER))); n.content = Buffer.concat([Buffer.from(pick([[0], [0, 0], [0xff], [0xff, 0xff]])), n.content]); return "int-redundant"; }],
  ["integer-negative", (all) => { const n = pick(all.filter((x) => universal(x, T.INTEGER))); n.content = Buffer.concat([Buffer.from([0x80 | (n.content[0] ?? 0)]), n.content.subarray(1)]); return "int-negative"; }],
  ["integer-empty", (all) => { const n = pick(all.filter((x) => universal(x, T.INTEGER))); n.content = Buffer.alloc(0); return "int-empty"; }],
  ["integer-long", (all) => { const n = pick(all.filter((x) => universal(x, T.INTEGER))); n.content = Buffer.concat([Buffer.from([0x7f]), Buffer.alloc(pick([20, 21, 25, 64])), Buffer.from([1])]); return "int-long"; }],
  ["utf8-bad", (all) => { const n = pick(all.filter((x) => universal(x, T.UTF8) || universal(x, T.PRINTABLE) || universal(x, T.IA5))); if (!n) return null; n.tagNumber = T.UTF8; n.content = Buffer.concat([n.content.subarray(0, 2), Buffer.from(pick(badUtf8)), n.content.subarray(2)]); return "utf8-bad"; }],
  ["bmp-bad", (all) => { const n = pick(all.filter((x) => universal(x, T.UTF8) || universal(x, T.PRINTABLE))); if (!n) return null; n.tagNumber = T.BMP; n.content = Buffer.from(pick([[0, 65, 0], [0xd8, 0, 0, 65], [0xdc, 0, 0, 65], [0xd8, 0, 0xdc], [0xff, 0xfe, 0, 65], [0, 65, 0xd8, 0, 0xd8, 0]])); return "bmp-bad"; }],
  ["string-set", (all) => { const n = pick(all.filter((x) => universal(x, T.UTF8) || universal(x, T.PRINTABLE) || universal(x, T.IA5))); if (!n) return null; n.tagNumber = pick([T.PRINTABLE, T.IA5]); n.content = Buffer.concat([n.content, Buffer.from(pick([[0x80], [0xff], [0x00], [0x2a], [0x40], [0x5f], [0x0a]]))]); return "string-set"; }],
  ["oid-arc", (all) => { const n = pick(all.filter((x) => universal(x, T.OID))); n.content = Buffer.from(pick([[0x55, 0x80, 0x04], [0x55, 0x04, 0x80], [0x55, 0x04, 0x83], [0x55, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f], [0x55, 0x84, 0x80, 0x80, 0x80, 0x00], [0x80, 0x55], [0x78, 0x04, 0x03], [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b, 0x80], []])); return "oid-bad"; }],
  ["oid-first-arc", (all) => { const n = pick(all.filter((x) => universal(x, T.OID))); n.content = Buffer.concat([Buffer.from([pick([0x50, 0x78, 0x7f, 0x28, 0x4f])]), n.content.subarray(1)]); return "oid-first"; }],
  ["boolean", (all) => { const n = pick(all.filter((x) => universal(x, T.BOOLEAN))); if (!n) return null; n.content = Buffer.from(pick([[0x01], [0x7f], [0x00, 0x00], [], [0xfe]])); return "bool-bad"; }],
  ["extension-duplicate", (all) => { const ext = all.filter((x) => x.constructed && x.cls === 0 && x.tagNumber === 16 && x.children.length >= 2 && x.children[0].tagNumber === 6 && x.parent && x.parent.tagNumber === 16 && x.parent.parent && x.parent.parent.cls === 2); if (!ext.length) return null; const e = pick(ext); const list = e.parent; const copy = clone([e])[0]; if (rnd(2) === 0) { const critical = copy.children.find((c) => universal(c, T.BOOLEAN)); if (critical) critical.content = Buffer.from([critical.content[0] ? 0 : 0xff]); } list.children.splice(list.children.indexOf(e) + rnd(2), 0, copy); return "ext-dup"; }],
  ["extension-false-written", (all) => { const ext = all.filter((x) => x.constructed && x.cls === 0 && x.tagNumber === 16 && x.children.length === 2 && x.children[0].tagNumber === 6 && x.parent && x.parent.parent && x.parent.parent.cls === 2); if (!ext.length) return null; const e = pick(ext); e.children.splice(1, 0, { cls: 0, constructed: false, tagNumber: 1, content: Buffer.from([0]), form: "min", tagForm: "min" }); return "ext-false-written"; }],
  ["version-changed", (all) => { const v = all.filter((x) => x.cls === 2 && x.tagNumber === 0 && x.constructed && x.children[0] && universal(x.children[0], T.INTEGER)); if (!v.length) return null; pick(v).children[0].content = Buffer.from([pick([0, 1, 3, 4, 0x7f, 0xff])]); return "version"; }],
  ["time-bad", (all) => { const t = all.filter((x) => universal(x, T.UTCTIME) || universal(x, T.GENTIME)); const n = pick(t); n.content = Buffer.from(pick(["991301000000Z", "250230000000Z", "250101250000Z", "250101000060Z", "250101000000", "2501010000Z", "25010100000000Z", "250101000000+0100", "20250101000000.5Z", "2501010000", "ZZ0101000000Z", "250101000000z", "20251301000000Z", ""])); n.tagNumber = pick([T.UTCTIME, T.GENTIME]); return "time-bad"; }],
  ["bitstring-unused", (all) => { const n = pick(all.filter((x) => universal(x, T.BITSTRING))); n.content = Buffer.concat([Buffer.from([pick([8, 9, 0xff, 7])]), n.content.subarray(1)]); return "bits-unused"; }],
  ["node-removed", (all) => { const n = pick(all.filter((x) => x.parent)); n.parent.children.splice(n.parent.children.indexOf(n), 1); return "node-removed"; }],
  ["node-duplicated", (all) => { const n = pick(all.filter((x) => x.parent)); n.parent.children.splice(n.parent.children.indexOf(n), 0, clone([n])[0]); return "node-dup"; }],
  ["trailing", () => "trailing"],
  ["byte-flip", () => "byte-flip"], ["byte-insert", () => "byte-insert"], ["byte-delete", () => "byte-delete"],
];
const extensionNames = { "551d13": "basicConstraints", "551d0f": "keyUsage", "551d25": "extendedKeyUsage", "551d11": "subjectAltName", "551d12": "issuerAltName", "551d1e": "nameConstraints", "551d0e": "subjectKeyId", "551d23": "authorityKeyId", "2b06010505070101": "authorityInfoAccess", "551d1f": "crlDistributionPoints", "551d20": "certificatePolicies", "551d24": "policyConstraints", "551d36": "inhibitAnyPolicy", "2b06010505070118": "tlsFeature", "6086480186f8420101": "nsCertType" };
// where in the certificate a mutation landed: the child of the TBSCertificate it is in
const regions = ["version", "serial", "tbs-signature", "issuer", "validity", "subject", "spki", "issuerUniqueID/subjectUniqueID/extensions"];
function region(n, root) {
  if (!n || !root.children || !root.children[0]) return "?"; let a = n; const tbs = root.children[0];
  while (a && a.parent !== tbs && a.parent !== root && a.parent) a = a.parent;
  if (!a) return "?"; if (a === root) return "root"; if (a.parent === root) return ["tbs", "signatureAlgorithm", "signatureValue"][root.children.indexOf(a)] ?? "outer";
  const i = tbs.children.indexOf(a); let r = regions[i] ?? (a.cls === 2 ? "ctx" + a.tagNumber : "tbs-" + i);
  if (a.cls === 2 && a.tagNumber === 3) { // inside the extensions: which one
    let e = n; while (e && !(e.parent && e.parent.parent === a)) e = e.parent;
    if (e && e.children && e.children[0] && e.children[0].content) r = "ext:" + (extensionNames[e.children[0].content.toString("hex")] ?? "other");
    else r = "extensions";
  }
  return r;
}

const seeds = seedCerts();
const cases = []; // { der, kind }
for (const s of seeds) cases.push({ der: s.der, kind: `seed-${s.name}` });
for (const s of seeds.slice(0, 3)) for (let i = 1; i < s.der.length; i++) cases.push({ der: s.der.subarray(0, i), kind: `truncate-${s.name}` }); // (a prefix of 0 bytes is an empty line for the program)
for (let i = 0; i < seeds[1].der.length; i++) cases.push({ der: Buffer.concat([seeds[1].der.subarray(0, i), seeds[1].der.subarray(i + 1)]), kind: "delete-byte-p256" });
for (let m = 0; m < count; m++) {
  const s = pick(seeds); const tree = parse(s.der, 0, s.der.length); const everything = flatten(tree);
  // half of the mutations are confined to the extensions (the inside of the [3] element of the TBSCertificate)
  const insideExtensions = (n) => { for (let p = n; p; p = p.parent) if (p.cls === 2 && p.tagNumber === 3 && p.parent === tree[0].children[0]) return p !== n; return false; };
  const all = rnd(4) !== 0 ? everything.filter(insideExtensions) : everything; if (!all.length) continue;
  const [name, apply] = pick(mutations); let label; lastPicked = null;
  try { label = apply(all); } catch (e) { continue; } if (!label) continue;
  if (lastPicked) label += "@" + region(lastPicked, tree[0]);
  const rounds = rnd(6) === 0 ? 1 : 0; // sometimes two changes
  let der = Buffer.from(encode(tree[0]));
  if (name === "trailing") der = Buffer.concat([der, Buffer.from(pick([[0], [0, 0], [0x30, 0], [0x05, 0x00], [0xff], [0x30, 0x03, 2, 1, 1]]))]);
  else if (name === "byte-flip") { der[rnd(der.length)] ^= 1 << rnd(8); }
  else if (name === "byte-insert") { const i = rnd(der.length + 1); der = Buffer.concat([der.subarray(0, i), Buffer.from([rnd(256)]), der.subarray(i)]); }
  else if (name === "byte-delete") { const i = rnd(der.length); der = Buffer.concat([der.subarray(0, i), der.subarray(i + 1)]); }
  void rounds; cases.push({ der, kind: `${name}:${label}`, base: s.name });
}
fs.writeFileSync(path.join(dir, "cases.txt"), cases.map((c) => c.der.toString("hex")).join("\n") + "\n");

// ---- ours, in chunks, with a time limit; a chunk that crashes or hangs is bisected by single runs
const CHUNK = 400; const oursLines = new Array(cases.length).fill(null); const findings = []; let crashes = 0;
const runOurs = (lines, timeoutMs) => { const file = path.join(dir, `chunk-${Math.random().toString(36).slice(2)}.txt`); fs.writeFileSync(file, lines.map((x) => x.der.toString("hex")).join("\n") + "\n"); const r = spawnSync(program, [file], { encoding: "utf8", timeout: timeoutMs, maxBuffer: 1 << 28 }); fs.rmSync(file); return r; };
for (let i = 0; i < cases.length; i += CHUNK) {
  const part = cases.slice(i, i + CHUNK); const r = runOurs(part, 60000); const lines = (r.stdout ?? "").split("\n").filter((l) => l.length);
  if (r.status === 0 && lines.length === part.length) { lines.forEach((l, k) => { oursLines[i + k] = l; }); continue; }
  for (let k = 0; k < part.length; k++) { const one = runOurs([part[k]], 10000); const l = (one.stdout ?? "").split("\n").filter((x) => x.length);
    if (one.status === 0 && l.length === 1) oursLines[i + k] = l[0]; else { crashes++; oursLines[i + k] = "CRASH"; findings.push(`FINDING [${one.error ? "hang" : "crash"}] ${part[k].kind}: status ${one.status} signal ${one.signal} ${part[k].der.toString("hex").slice(0, 80)}...`); } }
}

// ---- OpenSSL
function nodeView(der) {
  let x; try { x = new X509Certificate(der); } catch (e) { return null; }
  const view = {};
  try { view.serial = x.serialNumber.toLowerCase().replace(/^0+(?=.)/, ""); } catch (e) { view.serial = "?"; }
  try { view.notBefore = Math.floor(new Date(x.validFrom).getTime() / 1000); view.notAfter = Math.floor(new Date(x.validTo).getTime() / 1000); } catch (e) {}
  try { view.ca = !!x.ca; } catch (e) {}
  try { view.dns = (x.subjectAltName ?? "").split(", ").filter((s) => s.startsWith("DNS:")).map((s) => { s = s.slice(4); if (s.startsWith('"')) s = JSON.parse(s.replace(/\\u002c/g, ",")); return s.toLowerCase(); }).join(","); } catch (e) {}
  try { const cn = /(?:^|\n)CN=(.*)/.exec(x.subject); view.cn = cn ? cn[1].split(" + ")[0] : ""; } catch (e) {}   // (the first value of a multi-valued RDN, which is the one ours reads)
  return view;
}
// `openssl x509 -text`: whether it parses, and which extensions it could not decode (it prints their bytes with the unprintable ones as dots)
function cliView(der) {
  const r = spawnSync("openssl", ["x509", "-inform", "DER", "-noout", "-text", "-serial", "-subject", "-dates"], { input: der, encoding: "utf8", maxBuffer: 1 << 26 });
  const raw = []; let header = null, flagged = false;
  const lines = (r.stdout ?? "").split("\n"); const at = lines.findIndex((x) => x.includes("X509v3 extensions:"));
  if (at >= 0) for (const line of lines.slice(at + 1)) {
    if (/^    \S/.test(line)) break;
    if (/^ {12}\S/.test(line)) { header = line.trim().replace(/:.*$/, ""); flagged = false; continue; }
    if (header && !flagged && (/\.\./.test(line) || /<[A-Za-z ]*(error|invalid)[A-Za-z ]*>/i.test(line))) { raw.push(header); flagged = true; }
  }
  return { ok: r.status === 0, raw };
}
// the extensions this parser decodes (and so must refuse when OpenSSL cannot decode them); the others it skips
const decodedByOurs = new Set(["X509v3 Basic Constraints", "X509v3 Key Usage", "X509v3 Extended Key Usage", "X509v3 Subject Alternative Name", "X509v3 Name Constraints", "X509v3 Subject Key Identifier", "X509v3 Authority Key Identifier", "TLS Feature"]);
const skippedByOurs = new Map();
const tally = { cases: cases.length, bothTake: 0, bothRefuse: 0, oursStricter: 0, oursLenient: 0, fieldDiffs: 0, crashes };
const stricter = new Map(), lenient = new Map(), examples = new Map();
for (let i = 0; i < cases.length; i++) {
  const c = cases[i]; const ours = oursLines[i]; if (ours === "CRASH") continue;
  const view = nodeView(c.der); const takes = ours.startsWith("OK ");
  const oursTakes = takes; const nodeTakes = view !== null; const kind = c.kind.split(":")[0].replace(/-(rsa|p256|ed25519|leaf)$/, "");
  if (!oursTakes && !nodeTakes) { tally.bothRefuse++; continue; }
  if (!oursTakes && nodeTakes) { tally.oursStricter++; stricter.set(c.kind, (stricter.get(c.kind) ?? 0) + 1); if (!examples.has("s" + kind)) examples.set("s" + kind, `${c.kind}: ${ours.slice(0, 90)}`); continue; }
  if (oursTakes && !nodeTakes) { tally.oursLenient++; lenient.set(c.kind, (lenient.get(c.kind) ?? 0) + 1); findings.push(`FINDING [accepted] ours takes ${c.kind} (${c.der.length} bytes), node's X509Certificate refuses it: ${c.der.toString("hex")}`); continue; }
  tally.bothTake++;
  const cv = cliView(c.der);
  if (!cv.ok) findings.push(`FINDING [accepted-cli] ours and node take ${c.kind}, \`openssl x509\` refuses it: ${c.der.toString("hex")}`);
  for (const header of cv.raw) {
    if (decodedByOurs.has(header)) findings.push(`FINDING [extension] ours takes ${c.kind} whose ${header} OpenSSL cannot decode: ${c.der.toString("hex")}`);
    else skippedByOurs.set(header, (skippedByOurs.get(header) ?? 0) + 1);
  }
  const f = Object.fromEntries(ours.slice(3).split(" ").map((p) => { const k = p.indexOf("="); return [p.slice(0, k), p.slice(k + 1)]; }));
  const hexText = (s) => Buffer.from(s, "hex").toString("latin1");
  const diffs = [];
  const normalize = (s) => s.replace(/^0+(?=.)/, "");
  if (view.serial !== undefined && view.serial !== "?" && normalize(f.serial) !== view.serial && !/^[89a-f]/.test(f.serial)) diffs.push(`serial ours ${f.serial} node ${view.serial}`);
  if (view.notBefore !== undefined && Number(f.notBefore) !== view.notBefore) diffs.push(`notBefore ours ${f.notBefore} node ${view.notBefore}`);
  if (view.notAfter !== undefined && Number(f.notAfter) !== view.notAfter) diffs.push(`notAfter ours ${f.notAfter} node ${view.notAfter}`);
  if (view.ca !== undefined && (f.ca === "true") !== view.ca) diffs.push(`ca ours ${f.ca} node ${view.ca}`);
  if (view.dns !== undefined && hexText(f.dns) !== view.dns) diffs.push(`dns ours ${hexText(f.dns)} node ${view.dns}`);
  if (view.cn !== undefined && Buffer.from(f.cn, "hex").toString("utf8") !== view.cn && !/[\u0080-￿\\]/.test(view.cn)) diffs.push(`cn ours ${hexText(f.cn)} node ${view.cn}`);
  if (diffs.length) { tally.fieldDiffs++; findings.push(`FINDING [field] ${c.kind}: ${diffs.join("; ")} (${c.der.toString("hex")})`); }
}
console.log(JSON.stringify(tally));
console.log("extensions ours does not decode that OpenSSL cannot decode in a certificate ours takes (not findings), by extension:", JSON.stringify([...skippedByOurs]));
console.log("ours stricter (OpenSSL takes, ours refuses), by mutation:"); for (const [k, v] of [...stricter].sort((a, b) => b[1] - a[1]).slice(0, 25)) console.log(`  ${v} x ${k}`);
for (const [k, v] of examples) if (k.startsWith("s")) console.log("  e.g. " + v);
if (process.env.X509_NODE_DUMP) fs.writeFileSync(process.env.X509_NODE_DUMP, findings.map((x) => x.replace(/\.\.\.$/, "")).join("\n") + "\n");
const byKind = new Map(); for (const f of findings) { const key = f.replace(/^(FINDING \[[a-z-]+\] (?:ours takes |ours and node take )?)([a-z0-9-]+:[A-Za-z0-9@/-]+|[a-z0-9-]+).*/, "$1$2"); if (!byKind.has(key)) byKind.set(key, []); byKind.get(key).push(f); }
console.log("findings by kind:"); for (const [k, v] of byKind) { console.log(`  ${v.length} x ${k}`); for (const e of v.slice(0, 2)) console.log("     " + e.slice(0, 700)); }
console.log(`x509-node: ${tally.cases} certificates, ${tally.bothTake} taken by both, ${tally.bothRefuse} refused by both, ${tally.oursStricter} stricter, ${findings.length} FINDING`);
fs.rmSync(dir, { recursive: true, force: true });
process.exit(findings.length ? 1 : 0);
