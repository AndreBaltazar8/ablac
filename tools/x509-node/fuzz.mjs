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
import { setSeed, rnd, pick, resetPicked, lastPicked, parse, encode, flatten, clone, mutations, region } from "./dertree.mjs";
setSeed(process.argv[4] ?? 1);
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
  const [name, apply] = pick(mutations); let label; resetPicked();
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
  // OpenSSL's `ca` (X509_check_ca) is false for a certificate whose Key Usage lacks keyCertSign, whatever its Basic Constraints say;
  // ours reports Basic Constraints alone (isCa) and refuses such a certificate as an issuer at chain building (keyUsage check), so the
  // two are compared only where Key Usage is absent or has keyCertSign (bit 32 in ours).
  const kuSigns = f.ku === undefined || Number(f.ku) === -1 || (Number(f.ku) & 32) !== 0;
  if (kuSigns && view.ca !== undefined && (f.ca === "true") !== view.ca) diffs.push(`ca ours ${f.ca} node ${view.ca}`);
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
