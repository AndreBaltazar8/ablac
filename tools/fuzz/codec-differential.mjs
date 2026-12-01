import fs from "node:fs";
// Randomized cases for the stdlib's byte codecs (tests/cases/codec-differential) with Node's answers: base64Encode,
// base64Decode and base64DecodeOrNull (abla/crypto), hexEncode, hexDecode and hexDecodeOrNull, jwtBase64UrlEncode and
// jwtBase64UrlDecode (abla/jwt), and pemBase64Decode (abla/crypto/der). Encoders are Buffer's own. Decoders follow each
// function's documented strictness, which Buffer (lenient: it skips bad characters and stops early) doesn't have, so a
// decode is: valid exactly when the input is a well-formed encoding by that rule, and then Buffer's bytes for it.
//   base64Decode: length a multiple of 4, the alphabet A-Z a-z 0-9 + /, "=" only as the last one or two characters (bits
//   after the last character are ignored, as Buffer ignores them); "" when invalid (base64DecodeOrNull: null, "" for "").
//   hexDecode: an even number of hex digits, either case; "" when invalid (hexDecodeOrNull: null, "" for "").
//   jwtBase64UrlDecode: unpadded base64url, a length that isn't 1 more than a multiple of 4, and no set bits after the last
//   character (one encoding per byte string).
//   pemBase64Decode: line breaks, spaces and tabs skipped; then standard base64 with at most two "=" at the end, padded to a
//   multiple of 4; "" when invalid.
// Inputs are random bytes and valid encodings of them (long enough for the runtime's 32-byte vector paths), damaged at a
// random place: a character replaced, removed or added, padding moved (or "=" before a real last character), bits after the
// last character set, case flipped, a line break added.
//   node codec-differential.mjs cases SEED COUNT | expected SEED COUNT | compare CASES EXPECTED ANSWERS
// Strings are written as hex ("-" when empty); null as "null".
const [mode, seedText = "1", countText = "1000"] = process.argv.slice(2);
let seed = Number(seedText) >>> 0 || 1;
const next = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed; };
const below = (n) => next() % n;
const pick = (items) => items[below(items.length)];
const hex = (s) => s.length === 0 ? "-" : Buffer.from(s, "latin1").toString("hex");
const randomBytes = (max) => { let s = ""; const n = below(max + 1); for (let i = 0; i < n; i++) s += String.fromCharCode(below(4) ? below(256) : pick([0, 0xff, 0x41, 0x3e, 0x3f])); return s; };
const encode = (s, kind) => Buffer.from(s, "latin1").toString(kind);
const decodeBytes = (s, kind) => Buffer.from(s, kind).toString("latin1");

// One damage, or none, at a random place.
const strange = ["=", " ", "\n", "\t", "-", "_", "+", "/", ".", "\x00", "\x80", "\xff", "A", "g", "G", "z", "0", "=="];
function damage(s) {
    const r = below(10);
    if (r < 3 || s.length === 0 && r < 7) return s;
    const at = below(s.length + 1);
    if (r === 3) return s.slice(0, at) + pick(strange) + s.slice(at + 1);
    if (r === 4) return s.slice(0, at) + s.slice(at + 1);
    if (r === 5) return s.slice(0, at) + pick(strange) + s.slice(at);
    // Padding moved: removed, added, or "=" before the last character ("AB=C", which only a padded tail may look like).
    if (r === 6) return below(2) ? s.replace(/=+$/, "") + pick(["", "=", "==", "==="]) : s.length >= 2 ? s.slice(0, -2) + "=" + s.slice(-1) : s;
    if (r === 7) { const c = s.replace(/=+$/, ""); return c.slice(0, -1) + pick("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/-_") + s.slice(c.length); }
    if (r === 8) return s.replace(/[a-zA-Z]/, (c) => c === c.toUpperCase() ? c.toLowerCase() : c.toUpperCase());
    return s.slice(0, at) + "\n" + s.slice(at);
}
// Bytes just outside the base64 alphabet's ranges (around A-Z, a-z, 0-9, + and /), where a vector range check that is off
// by one would let one through: one of them in the first 32 bytes, inside the blocks the runtime decodes 16 at a time.
const edges = ["@", "[", "`", "{", ".", ",", ":", "*", "-", "_", " ", "\x7f"];
function edgeByte(s) {
    if (s.length < 8) return s;
    const at = below(Math.min(32, s.length - 4));
    return s.slice(0, at) + pick(edges) + s.slice(at + 1);
}
const b64Valid = (s) => s.length % 4 === 0 && /^[A-Za-z0-9+/]*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(s) && (s.length === 0 || /^[A-Za-z0-9+/=]*$/.test(s));
const strictB64 = (s) => s.length > 0 && b64Valid(s) ? decodeBytes(s, "base64") : null;
const strictHex = (s) => s.length % 2 === 0 && /^[0-9a-fA-F]*$/.test(s) ? decodeBytes(s, "hex") : null;
function strictUrl(s) {
    if (s.length % 4 === 1 || !/^[A-Za-z0-9_-]*$/.test(s)) return null;
    const bytes = decodeBytes(s, "base64url");
    return encode(bytes, "base64url") === s ? bytes : null;
}
function pem(s) {
    const t = s.replace(/[\n\r \t]/g, "");
    const m = /^([A-Za-z0-9+/]*)(=*)$/.exec(t);
    if (!m) return "";
    const left = m[1].length % 4, pad = m[2].length;
    if (pad > 2 || left === 1 || (left + pad) % 4 !== 0) return "";
    return decodeBytes(m[1], "base64");
}
const S = hex;
const ops = {
    base64Encode: () => { const b = randomBytes(80); return [[S(b)], hex(encode(b, "base64"))]; },
    base64Decode: () => { const e = encode(randomBytes(80), "base64"), t = below(4) ? damage(e) : edgeByte(e); const d = strictB64(t); return [[S(t)], hex(d ?? "")]; },
    base64DecodeOrNull: () => { const e = encode(randomBytes(80), "base64"), t = below(4) ? damage(e) : edgeByte(e); const d = t === "" ? "" : strictB64(t); return [[S(t)], d === null ? "null" : hex(d)]; },
    hexEncode: () => { const b = randomBytes(80); return [[S(b)], hex(encode(b, "hex"))]; },
    hexDecode: () => { const t = damage(below(2) ? encode(randomBytes(80), "hex") : encode(randomBytes(40), "hex").toUpperCase()); return [[S(t)], hex(strictHex(t) ?? "")]; },
    hexDecodeOrNull: () => { const t = damage(encode(randomBytes(80), "hex")); const d = t === "" ? "" : strictHex(t); return [[S(t)], d === null ? "null" : hex(d)]; },
    jwtEncode: () => { const b = randomBytes(80); return [[S(b)], hex(encode(b, "base64url"))]; },
    jwtDecode: () => { const t = damage(encode(randomBytes(80), "base64url")); const d = strictUrl(t); return [[S(t)], d === null ? "invalid" : hex(d)]; },
    pemDecode: () => { let t = encode(randomBytes(120), "base64"); if (below(2)) t = t.replace(/(.{64})/g, "$1\n"); t = damage(t); return [[S(t)], hex(pem(t))]; },
};
const names = Object.keys(ops);
if (mode === "compare") {
    const [casesFile, expectedFile, answersFile] = process.argv.slice(3);
    const lines = (f) => fs.readFileSync(f, "utf8").split("\n").slice(0, -1);
    const cases = lines(casesFile), expected = lines(expectedFile), answers = lines(answersFile);
    let differ = 0;
    for (let i = 0; i < cases.length; i++) if (expected[i] !== answers[i]) { differ += 1; if (differ <= 8) console.log(`${cases[i].slice(0, 300)}\tnode ${expected[i]}\tabla ${answers[i]}`); }
    if (cases.length !== answers.length) { console.log(`${answers.length} answers for ${cases.length} cases`); differ += 1; }
    console.log(differ === 0 ? `all ${cases.length} equal` : `${differ} of ${cases.length} differ`);
    process.exit(differ === 0 ? 0 : 1);
}
if (mode !== "cases" && mode !== "expected") { console.error("usage: node codec-differential.mjs cases|expected SEED COUNT, or compare CASES EXPECTED ANSWERS"); process.exit(2); }
const count = Number(countText);
for (let i = 0; i < count; i++) {
    const name = names[i % names.length];
    const [args, want] = ops[name]();
    console.log(mode === "cases" ? [name, ...args].join(" ") : want);
}
