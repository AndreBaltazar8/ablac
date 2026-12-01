// Structural fuzzing of the private key loader of abla/tls/pure (PKCS#8, PKCS#1 RSA, SEC1 EC, Ed25519, encrypted PKCS#8 with PBES2) against OpenSSL (node's createPrivateKey).
//
//   fuzz.mjs OUR_PARSE_PROGRAM [MUTANTS=3000] [SEED=1]     the program of tools/key-node/parse.ab, built
//
// Seed keys from openssl (RSA 2048, P-256, P-384, Ed25519; PKCS#8, and the traditional PKCS#1 and SEC1 forms; encrypted PKCS#8 with the passphrase "pw") each with a self-signed
// certificate. The key's DER is changed one place at a time with the mutations of tools/x509-node/dertree.mjs (non-minimal and indefinite lengths, overlong tags, integers with
// redundant or negative bytes, OIDs with overlong arcs, ...), every prefix of each key and every single-byte deletion of the shorter ones are added, and the key goes back into a PEM.
// Ours loads an identity only when the key is read and is the certificate's. A FINDING is a key ours loads that OpenSSL cannot read, or reads as a key that is not the certificate's,
// and any crash or hang. Keys OpenSSL reads and ours refuses are counted by mutation (DER strictness, and ours checks the RSA parameters are consistent).
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { createPrivateKey, createPublicKey, X509Certificate } from "node:crypto";
import { setSeed, rnd, pick, parse, encode, flatten, mutations } from "../x509-node/dertree.mjs";

const program = process.argv[2];
const count = Number(process.argv[3] ?? 3000);
setSeed(process.argv[4] ?? 1);
const dir = fs.mkdtempSync(path.join(process.env.KEY_NODE_TMP ?? os.tmpdir(), "key-node-"));
const sh = (args, input) => spawnSync("openssl", args, { cwd: dir, input, encoding: "buffer" });
const pem = (label, der) => `-----BEGIN ${label}-----\n${der.toString("base64").replace(/(.{64})/g, "$1\n")}\n-----END ${label}-----\n`.replace(/\n\n/g, "\n");
const derOf = (text) => Buffer.from(text.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, ""), "base64");

// ---- seeds
const seeds = [];
const kinds = [["rsa", ["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048"]], ["p256", ["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256"]], ["p384", ["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-384"]], ["ed25519", ["genpkey", "-algorithm", "ED25519"]]];
for (const [name, args] of kinds) {
  sh([...args, "-out", `${name}.pem`]);
  sh(["req", "-x509", "-key", `${name}.pem`, "-subj", "/CN=localhost", "-days", "30", "-out", `${name}.crt`]);
  const cert = fs.readFileSync(path.join(dir, `${name}.crt`), "utf8");
  seeds.push({ name: `${name}-pkcs8`, label: "PRIVATE KEY", der: derOf(fs.readFileSync(path.join(dir, `${name}.pem`), "utf8")), cert });
  if (name === "rsa") { sh(["rsa", "-in", "rsa.pem", "-traditional", "-out", "rsa-trad.pem"]); seeds.push({ name: "rsa-pkcs1", label: "RSA PRIVATE KEY", der: derOf(fs.readFileSync(path.join(dir, "rsa-trad.pem"), "utf8")), cert }); }
  if (name === "p256" || name === "p384") { sh(["ec", "-in", `${name}.pem`, "-out", `${name}-sec1.pem`]); seeds.push({ name: `${name}-sec1`, label: "EC PRIVATE KEY", der: derOf(fs.readFileSync(path.join(dir, `${name}-sec1.pem`), "utf8")), cert }); }
  if (name !== "p384") { sh(["pkcs8", "-topk8", "-in", `${name}.pem`, "-v2", "aes-256-cbc", "-v2prf", "hmacWithSHA256", "-passout", "pass:pw", "-out", `${name}-enc.pem`]); seeds.push({ name: `${name}-encrypted`, label: "ENCRYPTED PRIVATE KEY", der: derOf(fs.readFileSync(path.join(dir, `${name}-enc.pem`), "utf8")), cert }); }
}

// ---- cases
const cases = [];
for (const s of seeds) cases.push({ s, der: s.der, kind: `seed-${s.name}` });
for (const s of seeds) { const step = s.der.length > 300 ? 3 : 1; for (let i = 1; i < s.der.length; i += step) cases.push({ s, der: s.der.subarray(0, i), kind: `truncate-${s.name}` }); }
for (const s of seeds.filter((x) => x.der.length < 200)) for (let i = 0; i < s.der.length; i++) cases.push({ s, der: Buffer.concat([s.der.subarray(0, i), s.der.subarray(i + 1)]), kind: `delete-byte-${s.name}` });
for (let m = 0; m < count; m++) {
  const s = pick(seeds); const tree = parse(s.der, 0, s.der.length); const all = flatten(tree);
  const [name, apply] = pick(mutations); let label; try { label = apply(all); } catch (e) { continue; } if (!label) continue;
  let der = Buffer.from(encode(tree[0]));
  if (name === "trailing") der = Buffer.concat([der, Buffer.from(pick([[0], [0, 0], [0x30, 0], [0xff]]))]);
  else if (name === "byte-flip") der[rnd(der.length)] ^= 1 << rnd(8);
  else if (name === "byte-insert") { const i = rnd(der.length + 1); der = Buffer.concat([der.subarray(0, i), Buffer.from([rnd(256)]), der.subarray(i)]); }
  else if (name === "byte-delete") { const i = rnd(der.length); der = Buffer.concat([der.subarray(0, i), der.subarray(i + 1)]); }
  cases.push({ s, der, kind: `${name}:${label}`.replace(/@.*/, "") + `@${s.name}` });
}
const hex = (t) => Buffer.from(t).toString("hex");
fs.writeFileSync(path.join(dir, "cases.txt"), cases.map((c) => `${hex(c.s.cert)} ${hex(pem(c.s.label, c.der))}`).join("\n") + "\n");

// ---- ours, in chunks (a chunk that fails is run case by case)
const findings = []; const oursLines = new Array(cases.length).fill(null); let crashes = 0;
const runOurs = (list, timeoutMs) => { const file = path.join(dir, `chunk-${Math.random().toString(36).slice(2)}.txt`); fs.writeFileSync(file, list.map((c) => `${hex(c.s.cert)} ${hex(pem(c.s.label, c.der))}`).join("\n") + "\n"); const r = spawnSync(program, [file], { encoding: "utf8", timeout: timeoutMs, maxBuffer: 1 << 28 }); fs.rmSync(file); return r; };
const CHUNK = 200;
for (let i = 0; i < cases.length; i += CHUNK) {
  const part = cases.slice(i, i + CHUNK); const r = runOurs(part, 120000); const lines = (r.stdout ?? "").split("\n").filter((l) => l.length);
  if (r.status === 0 && lines.length === part.length) { lines.forEach((l, k) => { oursLines[i + k] = l; }); continue; }
  for (let k = 0; k < part.length; k++) { const one = runOurs([part[k]], 20000); const l = (one.stdout ?? "").split("\n").filter((x) => x.length);
    if (one.status === 0 && l.length === 1) oursLines[i + k] = l[0]; else { crashes++; oursLines[i + k] = "CRASH"; findings.push(`FINDING [${one.error ? "hang" : "crash"}] ${part[k].kind}: status ${one.status} signal ${one.signal} key ${part[k].der.toString("hex").slice(0, 120)}`); } }
}

// ---- OpenSSL: reads the key (and is it the certificate's)
const spkiOfCert = new Map();
const nodeView = (c) => {
  let key; try { key = createPrivateKey({ key: pem(c.s.label, c.der), format: "pem", passphrase: "pw" }); } catch (e) { return { reads: false }; }
  let mine; try { mine = createPublicKey(key).export({ type: "spki", format: "der" }); } catch (e) { return { reads: true, matches: false }; }
  if (!spkiOfCert.has(c.s.cert)) spkiOfCert.set(c.s.cert, new X509Certificate(c.s.cert).publicKey.export({ type: "spki", format: "der" }));
  return { reads: true, matches: Buffer.compare(mine, spkiOfCert.get(c.s.cert)) === 0 };
};
const tally = { cases: cases.length, bothTake: 0, bothRefuse: 0, oursStricter: 0, oursLoadsUnreadable: 0, oursLoadsOther: 0, crashes };
const stricter = new Map();
for (let i = 0; i < cases.length; i++) {
  const c = cases[i]; const ours = oursLines[i]; if (ours === "CRASH") continue; const takes = ours === "OK"; const v = nodeView(c);
  if (takes && !v.reads) { tally.oursLoadsUnreadable++; findings.push(`FINDING [accepted] ours loads ${c.kind}, OpenSSL cannot read it: ${c.s.label} ${c.der.toString("hex")}`); continue; }
  if (takes && !v.matches) { tally.oursLoadsOther++; findings.push(`FINDING [other-key] ours loads ${c.kind} as the certificate's key, OpenSSL reads another key: ${c.s.label} ${c.der.toString("hex")}`); continue; }
  if (takes) { tally.bothTake++; continue; }
  if (v.reads && v.matches) { tally.oursStricter++; const key = c.kind.split(":")[0].replace(/@.*/, "") + " (" + ours.slice(2, 60) + ")"; stricter.set(key, (stricter.get(key) ?? 0) + 1); continue; }
  tally.bothRefuse++;
}
console.log(JSON.stringify(tally));
console.log("ours stricter (OpenSSL reads the key, ours refuses), by mutation:"); for (const [k, v] of [...stricter].sort((a, b) => b[1] - a[1]).slice(0, 25)) console.log(`  ${v} x ${k}`);
const byKind = new Map(); for (const f of findings) { const key = f.replace(/^(FINDING \[[a-z-]+\] (?:ours loads )?)([A-Za-z0-9:@-]+).*/, "$1$2"); if (!byKind.has(key)) byKind.set(key, []); byKind.get(key).push(f); }
console.log("findings by kind:"); for (const [k, v] of byKind) { console.log(`  ${v.length} x ${k}`); for (const e of v.slice(0, 2)) console.log("     " + e.slice(0, 4000)); }
console.log(`key-node: ${tally.cases} keys, ${tally.bothTake} loaded by both, ${tally.oursStricter} stricter, ${findings.length} FINDING`);
fs.rmSync(dir, { recursive: true, force: true });
process.exit(findings.length ? 1 : 0);
