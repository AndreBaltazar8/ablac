// The DER tree, its mutations and the random numbers shared by tools/x509-node/fuzz.mjs and tools/key-node/fuzz.mjs.
export let lastPicked = null;
let seed = 1n;
export const setSeed = (value) => { seed = BigInt(value); };
export const rnd = (n) => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number((seed >> 33n) % BigInt(n)); };
export const resetPicked = () => { lastPicked = null; };
export const pick = (a) => { const r = a[rnd(a.length)]; if (r && typeof r === "object" && "cls" in r) lastPicked = r; return r; };
// ---- DER tree
export function parse(buf, at, end) {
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
export function encode(node) {
  let body;
  if (node.constructed) body = Buffer.concat(node.children.map(encode)); else body = Buffer.from(node.content);
  const parts = [Buffer.from(tagBytes(node)), Buffer.from(lenBytes(body.length, node)), body];
  if (node.form === "indef") parts.push(Buffer.from([0, 0]));
  return Buffer.concat(parts);
}
export const flatten = (nodes, parent = null, out = []) => { for (const n of nodes) { n.parent = parent; out.push(n); if (n.children) flatten(n.children, n, out); } return out; };
export const clone = (nodes) => nodes.map((n) => ({ ...n, children: n.children ? clone(n.children) : undefined, content: n.content ? Buffer.from(n.content) : undefined, parent: undefined }));
export const universal = (n, tag) => n.cls === 0 && !n.constructed && n.tagNumber === tag;
export const T = { BOOLEAN: 1, INTEGER: 2, BITSTRING: 3, OCTET: 4, OID: 6, UTF8: 12, PRINTABLE: 19, T61: 20, IA5: 22, UTCTIME: 23, GENTIME: 24, BMP: 30 };

// ---- mutations: each takes a tree and returns a label (or null if it does not apply)
const badUtf8 = [[0xc0, 0xaf], [0xe0, 0x80, 0xaf], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xc3], [0xff], [0x80], [0xf8, 0x88, 0x80, 0x80, 0x80], [0xef, 0xbf]];
export const mutations = [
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
export const extensionNames = { "551d13": "basicConstraints", "551d0f": "keyUsage", "551d25": "extendedKeyUsage", "551d11": "subjectAltName", "551d12": "issuerAltName", "551d1e": "nameConstraints", "551d0e": "subjectKeyId", "551d23": "authorityKeyId", "2b06010505070101": "authorityInfoAccess", "551d1f": "crlDistributionPoints", "551d20": "certificatePolicies", "551d24": "policyConstraints", "551d36": "inhibitAnyPolicy", "2b06010505070118": "tlsFeature", "6086480186f8420101": "nsCertType" };
// where in the certificate a mutation landed: the child of the TBSCertificate it is in
const regions = ["version", "serial", "tbs-signature", "issuer", "validity", "subject", "spki", "issuerUniqueID/subjectUniqueID/extensions"];
export function region(n, root) {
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

