import fs from "node:fs";
// Randomized cases for abla/text's byte and UTF-8 functions (tests/cases/text-differential), with the results Node gives for
// them. Abla strings are bytes; a byte string here is a JavaScript string of latin1 characters (one per byte), so String's
// own split, indexOf, lastIndexOf, includes, startsWith, endsWith and replaceAll answer the byte-level questions, and
// TextDecoder (fatal) and String.fromCodePoint the UTF-8 ones. Where Abla documents its own rule for an edge (an empty
// separator or `old`, `from` past the end, ASCII-only whitespace and case), the reference follows that rule, named below.
//   node text-differential.mjs cases SEED COUNT   one case per line: "<op> <args>" (strings as hex, "-" when empty, ints decimal)
//   node text-differential.mjs expected SEED COUNT   the answer for each of those cases, in the format main.ab prints
//   node text-differential.mjs compare CASES EXPECTED ANSWERS   the cases whose answer differs from Node's (exit 1 if any)
// Output formats: a string as hex ("-" when empty), an int in decimal, a bool as true/false, a string array as its size then
// each piece's hex, Utf8Info as "<valid> <codePoints> <errorOffset>". join's parts are one argument: "none", or each piece's hex
// ("-" when empty) separated by commas. percentDecode prints "null" for no result. A parsed JSON value prints as a tree:
// n, t, f, s<hex> for a string, d<signed bits of its double>:<its int, or - when it has none> for a number, [a,b] for an
// array, {k<hex>=value,...} for an object (in its members' order), and "fail" when the parse fails.
const [mode, seedText = "1", countText = "1000"] = process.argv.slice(2);
let seed = Number(seedText) >>> 0 || 1;
const next = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed; };
const below = (n) => next() % n;
const pick = (items) => items[below(items.length)];
// A seeded number in [0, 1): every random choice comes from the one xorshift stream, so cases and expected agree.
const unit = () => next() / 4294967296;

// Pieces a string is made of: ASCII letters from a small alphabet (so needles match often), whitespace that Abla trims
// (9-13, 32) and look-alikes it doesn't (0x85, 0xa0, 0x1c), valid UTF-8 at every length edge, and invalid UTF-8: lone
// continuations, overlongs, surrogates, past U+10FFFF, bytes that never start a sequence, and cut sequences.
const utf8 = (cp) => Buffer.from(String.fromCodePoint(cp), "utf8").toString("latin1");
const valid = [0x41, 0x7f, 0x80, 0xe9, 0x7ff, 0x800, 0x20ac, 0xd7ff, 0xe000, 0xfffd, 0xffff, 0x10000, 0x1f600, 0x10ffff].map(utf8);
const bytes = (...b) => String.fromCharCode(...b);
const invalid = [bytes(0x80), bytes(0xbf), bytes(0xc0, 0x80), bytes(0xc1, 0xbf), bytes(0xe0, 0x80, 0x80), bytes(0xe0, 0x9f, 0xbf),
    bytes(0xed, 0xa0, 0x80), bytes(0xed, 0xbf, 0xbf), bytes(0xf0, 0x80, 0x80, 0x80), bytes(0xf4, 0x90, 0x80, 0x80), bytes(0xf5),
    bytes(0xff), bytes(0xfe), bytes(0xc3), bytes(0xe2, 0x82), bytes(0xf0, 0x9f, 0x98), bytes(0xc3, 0x41), bytes(0xe2, 0x41, 0x82)];
const letters = ["a", "b", "a", "b", "A", "B", "c", "Z", "z", "0", "_", "."];
const spaces = [" ", "\t", "\n", "\v", "\f", "\r", bytes(0x85), bytes(0xa0), bytes(0x1c), bytes(0)];

function piece(kinds) {
    const kind = pick(kinds);
    if (kind === "letter") return pick(letters);
    if (kind === "space") return pick(spaces);
    if (kind === "valid") return pick(valid);
    return pick(invalid);
}
// A string of up to `max` pieces; `utf8Only` leaves out invalid pieces.
function text(max, utf8Only = false) {
    const kinds = utf8Only ? ["letter", "letter", "space", "valid"] : ["letter", "letter", "letter", "space", "valid", "invalid"];
    let s = "";
    const n = below(max + 1);
    for (let i = 0; i < n; i++) s += piece(kinds);
    return s;
}
// A needle: often a piece of `s` (so it occurs), sometimes empty, sometimes random.
function needle(s) {
    const r = below(10);
    if (r === 0) return "";
    if (r < 6 && s.length > 0) { const b = below(s.length); return s.slice(b, b + 1 + below(Math.min(4, s.length - b))); }
    return text(2);
}

const hex = (s) => s.length === 0 ? "-" : Buffer.from(s, "latin1").toString("hex");
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const decodes = (s) => { try { decoder.decode(Buffer.from(s, "latin1")); return true; } catch { return false; } };
// The longest prefix that is whole valid UTF-8, and its code points.
function validPrefix(s) {
    for (let k = s.length; k >= 0; k--) if (decodes(s.slice(0, k))) {
        return { size: k, points: [...decoder.decode(Buffer.from(s.slice(0, k), "latin1"))].map((c) => c.codePointAt(0)) };
    }
    return { size: 0, points: [] };
}
// The byte offset after `p` code points of the valid prefix, or -1 (Abla stops at invalid UTF-8 only once it must pass it).
function byteOffset(s, p) {
    if (p < 0) return -1;
    const { points } = validPrefix(s);
    if (p > points.length) return -1;
    return points.slice(0, p).reduce((size, c) => size + utf8(c).length, 0);
}
// Abla trims bytes 9-13 and 32 only (its documented ASCII whitespace), not String.trim's wider set.
const lead = /^[\t\n\v\f\r ]+/, tail = /[\t\n\v\f\r ]+$/;

// Each makes a case: its arguments as printed, and Node's answer.
const S = hex, I = (n) => `${n}`;
const ops = {
    // An empty separator leaves the string whole (Abla's rule; String.split would cut every character).
    split: () => { const s = text(10), sep = needle(s); const parts = sep === "" ? [s] : s.split(sep); return [[S(s), S(sep)], [parts.length, ...parts.map(hex)].join(" ")]; },
    // An empty `old` replaces nothing (Abla's rule; replaceAll would insert between every character).
    replace: () => { const s = text(10), old = needle(s), rep = text(3); return [[S(s), S(old), S(rep)], hex(old === "" ? s : s.replaceAll(old, () => rep))]; },
    // `from` past the end gives -1 (Abla's rule; String.indexOf answers the length for an empty needle there); below 0 counts as 0.
    indexOf: () => { const s = text(10), n = needle(s), from = below(s.length + 4) - 2; return [[S(s), S(n), I(from)], I(from > s.length ? -1 : s.indexOf(n, Math.max(from, 0)))]; },
    lastIndexOf: () => { const s = text(10), n = needle(s); return [[S(s), S(n)], I(s.lastIndexOf(n))]; },
    contains: () => { const s = text(10), n = needle(s); return [[S(s), S(n)], `${s.includes(n)}`]; },
    startsWith: () => { const s = text(8), n = below(2) ? s.slice(0, below(s.length + 1)) : needle(s); return [[S(s), S(n)], `${s.startsWith(n)}`]; },
    endsWith: () => { const s = text(8), n = below(2) ? s.slice(below(s.length + 1)) : needle(s); return [[S(s), S(n)], `${s.endsWith(n)}`]; },
    // Runs of Abla's ASCII whitespace are one separator and no piece is empty: s.trim().split(/\s+/) without its [""] for a blank string, and with
    // \s narrowed to the ASCII whitespace (JS's also takes 0xa0, which the whitespace look-alikes in the text must not be).
    splitWhitespace: () => { const s = text(10); const parts = s.split(/[\t\n\v\f\r ]+/).filter((p) => p !== ""); return [[S(s)], [parts.length, ...parts.map(hex)].join(" ")]; },
    trim: () => { const s = text(8); return [[S(s)], hex(s.replace(lead, "").replace(tail, ""))]; },
    trimStart: () => { const s = text(8); return [[S(s)], hex(s.replace(lead, ""))]; },
    trimEnd: () => { const s = text(8); return [[S(s)], hex(s.replace(tail, ""))]; },
    // ASCII letters only (Abla's rule): String.toUpperCase would also map latin1 letters such as 0xe9.
    uppercase: () => { const s = text(8); return [[S(s)], hex(s.replace(/[a-z]+/g, (m) => m.toUpperCase()))]; },
    lowercase: () => { const s = text(8); return [[S(s)], hex(s.replace(/[A-Z]+/g, (m) => m.toLowerCase()))]; },
    join: () => { const parts = Array.from({ length: below(4) }, () => text(3)), sep = text(2); return [[parts.length === 0 ? "none" : parts.map(hex).join(","), S(sep)], hex(parts.join(sep))]; },
    isValidUtf8: () => { const s = text(8); return [[S(s)], `${decodes(s)}`]; },
    utf8Info: () => { const s = text(8), p = validPrefix(s); return [[S(s)], decodes(s) ? `true ${p.points.length} -1` : `false ${p.points.length} ${p.size}`]; },
    codePointCount: () => { const s = text(8); return [[S(s)], I(decodes(s) ? validPrefix(s).points.length : -1)]; },
    codePointAt: () => { const s = text(8), p = below(s.length + 3) - 1, points = validPrefix(s).points; return [[S(s), I(p)], I(p >= 0 && p < points.length ? points[p] : -1)]; },
    utf8ByteOffset: () => { const s = text(8), p = below(s.length + 3) - 1; return [[S(s), I(p)], I(byteOffset(s, p))]; },
    codePointSlice: () => { const s = text(8), b = below(s.length + 3) - 1, e = below(s.length + 3) - 1, x = byteOffset(s, b), y = byteOffset(s, e); return [[S(s), I(b), I(e)], hex(x >= 0 && y >= x ? s.slice(x, y) : "")]; },
    // A byte slice inside the string (Abla stops the program outside it).
    slice: () => { const s = text(8), b = below(s.length + 1), e = b + below(s.length - b + 1); return [[S(s), I(b), I(e)], hex(s.slice(b, e))]; },
    utf8Encode: () => { const c = pick([below(0x80), below(0x800), below(0x10000), 0x10000 + below(0x100000), 0xd800 + below(0x800), 0x110000 + below(1000), -1 - below(5), 0x10ffff, 0xd7ff, 0xe000]); return [[I(c)], hex(c < 0 || c > 0x10ffff || (c >= 0xd800 && c <= 0xdfff) ? "" : utf8(c))]; },
    // The scalar whose bytes start at `offset`, or -1: the one length (1 to 4) whose bytes decode to exactly one code point.
    utf8DecodeAt: () => { const s = text(6), o = below(s.length + 3) - 1; let want = -1;
        if (o >= 0 && o < s.length) for (let k = 1; k <= 4 && o + k <= s.length; k++) {
            const part = s.slice(o, o + k);
            if (decodes(part)) { const cps = [...decoder.decode(Buffer.from(part, "latin1"))]; if (cps.length === 1) { want = cps[0].codePointAt(0); break; } }
        }
        return [[S(s), I(o)], I(want)]; },
};
// Abla's padding: `pad` repeated a whole code point at a time (a byte not in a valid sequence is a unit of its own) until
// `length` bytes, stopping at a unit that would not fit (stdlib/abla/text textPadding). With an ASCII pad that is String's
// own padStart and padEnd.
function padding(s, length, pad) {
    let out = "", missing = length - s.length, at = 0;
    while (missing > 0 && pad.length > 0) {
        if (at >= pad.length) at = 0;
        let unit = 1;
        for (let k = 1; k <= 4 && at + k <= pad.length; k++) {
            const part = pad.slice(at, at + k);
            if (decodes(part) && [...decoder.decode(Buffer.from(part, "latin1"))].length === 1) { unit = k; break; }
        }
        if (unit > missing) break;
        out += pad.slice(at, at + unit); missing -= unit; at += unit;
    }
    return out;
}
const ascii = (s) => /^[\x00-\x7f]*$/.test(s);
// Percent encoding keeps A-Z, a-z, 0-9 and -._~ and writes every other byte as %XX (uppercase); with `query` a space is +.
// On valid UTF-8 that is encodeURIComponent with !'()* escaped too.
function percentEncode(s, query) {
    if (decodes(s)) {
        const e = encodeURIComponent(decoder.decode(Buffer.from(s, "latin1"))).replace(/[!'()*]/g, (c) => "%" + c.charCodeAt(0).toString(16).toUpperCase());
        return query ? e.replace(/%20/g, "+") : e;
    }
    let out = "";
    for (const c of s) { const b = c.charCodeAt(0); out += /[A-Za-z0-9._~-]/.test(c) ? c : query && b === 32 ? "+" : "%" + b.toString(16).toUpperCase().padStart(2, "0"); }
    return out;
}
// Percent decoding: null for a % without two hex digits after it or a result that isn't valid UTF-8; with `query` a raw +
// is a space. On ASCII input that is decodeURIComponent (after the + rule).
function percentDecode(s, query) {
    if (ascii(s)) { try { return Buffer.from(decodeURIComponent(query ? s.replace(/\+/g, " ") : s), "utf8").toString("latin1"); } catch { return null; } }
    let out = "";
    for (let i = 0; i < s.length; i++) {
        if (s[i] === "%") { if (!/^[0-9A-Fa-f]{2}$/.test(s.slice(i + 1, i + 3))) return null; out += String.fromCharCode(parseInt(s.slice(i + 1, i + 3), 16)); i += 2; }
        else out += query && s[i] === "+" ? " " : s[i];
    }
    return decodes(out) ? out : null;
}
function percentText() {
    let s = "";
    const n = below(8);
    for (let i = 0; i < n; i++) {
        const r = below(9);
        if (r === 0) s += "%" + pick("0123456789abcdefABCDEF") + pick("0123456789abcdefABCDEF");
        else if (r === 1) s += pick(["%20", "%2B", "%25", "%C3%A9", "%e2%82%ac", "%F0%9F%98%80", "%C3", "%80", "%ED%A0%80", "%C0%AF", "%FF"]);
        else if (r === 2) s += pick(["%", "%G1", "%4", "%%", "+", "+", " "]);
        else s += piece(["letter", "letter", "space", "valid", "invalid"]);
    }
    return s;
}

// JSON texts: values built at random, with string escapes of every kind (lone surrogates included), number spellings at
// the edges of int and double, nesting near the 256-level limit, whitespace JSON allows and some it doesn't, and
// damage: trailing input, a trailing comma, a missing colon, a cut, a byte order mark.
const numberTexts = ["0", "-0", "1", "-1", "0.0", "-0.0", "1e2", "1E+2", "1e-2", "1.5e-3", "9007199254740993", "9223372036854775807",
    "9223372036854775808", "-9223372036854775808", "-9223372036854775809", "1e400", "-1e400", "1e-400", "-1e-400", "4.9e-324",
    "2.4703282292062327e-324", "2.4703282292062328e-324", "2.2250738585072011e-308", "1.7976931348623157e308",
    "1.7976931348623158e308", "0.1", "123456789012345678901234567890", "1e21", "1e-7"];
const badNumbers = ["01", "1.", "-", ".5", "+1", "1e", "0x10", "NaN", "Infinity", "--1", "1.e2", "-.1", "00"];
function jsonNumber() {
    const r = below(10);
    if (r < 4) return pick(numberTexts);
    if (r < 6) return `${below(2) ? "-" : ""}${below(1000000)}`;
    if (r < 9) { const x = (unit() - 0.5) * 10 ** (below(40) - 20); return `${x}`; }
    return pick(badNumbers);
}
const jsonEscapes = ["\\\"", "\\\\", "\\/", "\\b", "\\f", "\\n", "\\r", "\\t", "\\u0041", "\\u00e9", "\\u00E9", "\\u20ac", "\\uFFFF",
    "\\u0000", "\\u001f", "\\ud83d\\ude00", "\\uD83D\\uDE00", "\\ud800", "\\udc00", "\\ud800\\u0041", "\\udbff\\udfff", "\\ud800x"];
const badEscapes = ["\\x41", "\\u12", "\\u12g4", "\\", "\\a", "\\U0041"];
function jsonStringText(key) {
    let s = key ? "k" : "";
    const n = below(6);
    for (let i = 0; i < n; i++) {
        const r = below(20);
        if (r < 8) s += pick(letters);
        else if (r < 13) s += pick(jsonEscapes);
        else if (r < 16) s += pick(valid);
        else if (r === 16) s += pick([bytes(0x7f), " "]);
        else if (r === 17) s += pick([bytes(0x1f), bytes(0x0a), bytes(0x09)]);
        else if (r === 18) s += pick(invalid);
        else s += pick(badEscapes);
    }
    return `"${s}"`;
}
const space = () => below(4) ? "" : pick([" ", "\n", "\t", "\r", " \n ", bytes(0x0b), bytes(0x0c), bytes(0xa0)]);
function jsonValue(depth) {
    const r = below(depth > 4 ? 6 : 10);
    if (r === 0) return pick(["null", "true", "false", "nul", "True"]);
    if (r < 3) return jsonNumber();
    if (r < 6) return jsonStringText(false);
    if (r < 8) { const n = below(4); return "[" + Array.from({ length: n }, () => space() + jsonValue(depth + 1) + space()).join(",") + "]"; }
    const n = below(4);
    // A repeated key now and then: JSON.parse keeps its first position and its last value, as Abla's merging limits do.
    const keys = Array.from({ length: n }, () => jsonStringText(true));
    if (n > 1 && below(4) === 0) keys[n - 1] = keys[0];
    return "{" + keys.map((k) => space() + k + space() + ":" + space() + jsonValue(depth + 1)).join(",") + "}";
}
function jsonText() {
    const r = below(20);
    if (r === 0) { const n = pick([255, 256, 257, 300]), inner = below(2) ? "" : "1"; return "[".repeat(n) + inner + "]".repeat(n); }
    let t = space() + jsonValue(0) + space();
    const damage = below(12);
    if (damage === 0) t += pick(["x", "1", ",", "]", "}", " null"]);
    else if (damage === 1) t = t.slice(0, below(t.length + 1));
    else if (damage === 2) t = t.replace(/\]$/, ",]").replace(/\}$/, ",}");
    else if (damage === 3) t = t.replace(":", "");
    else if (damage === 4) t = utf8(0xfeff) + t;
    return t;
}
// Whether any string in the JSON text (keys, and values a repeated key later replaces, included) holds a lone surrogate:
// its characters and escapes as UTF-16, checked string by string. Only for text JSON.parse accepts.
function loneSurrogate(json) {
    let inString = false, units = "";
    for (let i = 0; i < json.length; i++) {
        const c = json[i];
        if (!inString) { if (c === "\"") { inString = true; units = ""; } continue; }
        if (c === "\"") { if (!units.isWellFormed()) return true; inString = false; }
        else if (c === "\\") { const e = json[i + 1]; if (e === "u") { units += String.fromCharCode(parseInt(json.slice(i + 2, i + 6), 16)); i += 5; } else { units += e; i += 1; } }
        else units += c;
    }
    return false;
}
// The tree of a JSON.parse result, as main.ab prints it, or "fail" where Abla must refuse: a parse JSON.parse refuses, a
// lone surrogate in any string of the text (an Abla string holds UTF-8, which has none), or a value nested deeper than 256
// levels (jsonParse's limit, the top value being level 1).
class Num { constructor(value, source) { this.value = value; this.source = source; } }
const view = new DataView(new ArrayBuffer(8));
const doubleBits = (x) => { view.setFloat64(0, x); return view.getBigInt64(0).toString(); };
function jsonTree(text) {
    if (!decodes(text)) return "fail";
    let value;
    const json = decoder.decode(Buffer.from(text, "latin1"));
    try { value = JSON.parse(json, (k, v, context) => typeof v === "number" ? new Num(v, context.source) : v); }
    catch { return "fail"; }
    let deep = false, lone = false;
    const tree = (v, depth) => {
        if (depth > 256) deep = true;
        if (v === null) return "n";
        if (v === true) return "t";
        if (v === false) return "f";
        if (v instanceof Num) {
            const int = /^-?(0|[1-9][0-9]*)$/.test(v.source) && BigInt(v.source) >= -(2n ** 63n) && BigInt(v.source) < 2n ** 63n ? BigInt(v.source).toString() : "-";
            return `d${doubleBits(v.value)}:${int}`;
        }
        if (typeof v === "string") { if (!v.isWellFormed()) lone = true; return "s" + hex(Buffer.from(v, "utf8").toString("latin1")); }
        if (Array.isArray(v)) return "[" + v.map((x) => tree(x, depth + 1)).join(",") + "]";
        return "{" + Object.keys(v).map((k) => { if (!k.isWellFormed()) lone = true; return "k" + hex(Buffer.from(k, "utf8").toString("latin1")) + "=" + tree(v[k], depth + 1); }).join(",") + "}";
    };
    const out = tree(value, 1);
    return deep || lone || loneSurrogate(json) ? "fail" : out;
}
const jsonFloats = () => {
    const r = below(6);
    if (r === 0) return pick(["0", "-9223372036854775808", "9218868437227405312", "-4503599627370496", "9221120237041090560", "1", "4890909195324358656", "4372995238176751616", "4503599627370495", "9218868437227405311"]);
    if (r === 1) return doubleBits(pick([1e21, 1e-7, 1e20, 1e-6, 0.1, -0.5, 2 ** 53, 2 ** 53 + 2, 5e-324, 1.7976931348623157e308, 123456.789]));
    if (r < 4) return doubleBits((unit() - 0.5) * 10 ** (below(60) - 30));
    view.setUint32(0, next()); view.setUint32(4, next()); return view.getBigInt64(0).toString();
};
const fromBits = (b) => { view.setBigInt64(0, BigInt(b)); return view.getFloat64(0); };
Object.assign(ops, {
    padStart: () => { const s = text(4), length = below(s.length + 10) - 2, pad = below(5) ? text(2) : ""; return [[S(s), I(length), S(pad)], hex(ascii(pad) ? (length < 0 ? s : s.padStart(length, pad)) : padding(s, length, pad) + s)]; },
    padEnd: () => { const s = text(4), length = below(s.length + 10) - 2, pad = below(5) ? text(2) : ""; return [[S(s), I(length), S(pad)], hex(ascii(pad) ? (length < 0 ? s : s.padEnd(length, pad)) : s + padding(s, length, pad))]; },
    // A count below 1 gives "" (String.repeat throws for a negative one).
    repeat: () => { const s = text(3), c = below(8) - 2; return [[S(s), I(c)], hex(c <= 0 ? "" : s.repeat(c))]; },
    percentEncode: () => { const s = text(6), q = below(2) === 1; return [[S(s), `${q}`], hex(percentEncode(s, q))]; },
    percentDecode: () => { const s = percentText(), q = below(2) === 1; const d = percentDecode(s, q); return [[S(s), `${q}`], d === null ? "null" : hex(d)]; },
    jsonParse: () => { const t = jsonText(); return [[S(t)], jsonTree(t)]; },
    jsonParse2: () => { const t = jsonText(); return [[S(t)], jsonTree(t)]; },
    // A string as JSON text: JSON.stringify's escapes on valid UTF-8, the text null on invalid UTF-8 (jsonStringify's rule).
    jsonQuote: () => { const s = below(3) ? text(6) : text(6, true); return [[S(s)], decodes(s) ? hex(Buffer.from(JSON.stringify(decoder.decode(Buffer.from(s, "latin1"))), "utf8").toString("latin1")) : hex("null")]; },
    // A double as JSON text: JSON.stringify's exact text (f64Text writes Number#toString's, "0" for both zeros), null for NaN
    // and the infinities.
    jsonFloat: () => { const b = jsonFloats(); return [[b], hex(JSON.stringify(fromBits(b)))]; },
});
// abla/text's prefix, suffix and separator helpers (removePrefix .. splitOnce): String's own startsWith, endsWith, indexOf and lastIndexOf,
// which answer 0 and the length for an empty separator as Abla does. `missing` is the argument that stands in for "no separator" ("-" is
// the empty string, "default" leaves the argument out, so the whole text comes back).
const missingArg = (s) => { const r = below(3); return r === 0 ? ["default", s] : r === 1 ? ["-", ""] : (() => { const m = text(3); return [hex(m), m]; })(); };
Object.assign(ops, {
    removePrefix: () => { const s = text(8), n = below(2) ? s.slice(0, below(s.length + 1)) : needle(s); return [[S(s), S(n)], hex(s.startsWith(n) ? s.slice(n.length) : s)]; },
    removeSuffix: () => { const s = text(8), n = below(2) ? s.slice(below(s.length + 1)) : needle(s); return [[S(s), S(n)], hex(s.endsWith(n) ? s.slice(0, s.length - n.length) : s)]; },
    removePrefixOrNull: () => { const s = text(8), n = below(2) ? s.slice(0, below(s.length + 1)) : needle(s); return [[S(s), S(n)], s.startsWith(n) ? `some ${hex(s.slice(n.length))}` : "null"]; },
    removeSuffixOrNull: () => { const s = text(8), n = below(2) ? s.slice(below(s.length + 1)) : needle(s); return [[S(s), S(n)], s.endsWith(n) ? `some ${hex(s.slice(0, s.length - n.length))}` : "null"]; },
    substringBefore: () => { const s = text(10), n = needle(s), [arg, m] = missingArg(s), i = s.indexOf(n); return [[S(s), S(n), arg], hex(i < 0 ? m : s.slice(0, i))]; },
    substringAfter: () => { const s = text(10), n = needle(s), [arg, m] = missingArg(s), i = s.indexOf(n); return [[S(s), S(n), arg], hex(i < 0 ? m : s.slice(i + n.length))]; },
    substringBeforeLast: () => { const s = text(10), n = needle(s), [arg, m] = missingArg(s), i = s.lastIndexOf(n); return [[S(s), S(n), arg], hex(i < 0 ? m : s.slice(0, i))]; },
    substringAfterLast: () => { const s = text(10), n = needle(s), [arg, m] = missingArg(s), i = s.lastIndexOf(n); return [[S(s), S(n), arg], hex(i < 0 ? m : s.slice(i + n.length))]; },
    splitOnce: () => { const s = text(10), n = needle(s), i = s.indexOf(n); return [[S(s), S(n)], i < 0 ? "null" : `pair ${hex(s.slice(0, i))} ${hex(s.slice(i + n.length))}`]; },
});

// abla/array/query on arrays of int (the values are int64: the sums and keys wrap as Abla's `+`, `*` and `-` do), of f64 and of string. An array is
// "none" or its elements separated by commas; a block is a kind and an int `t` that stand for one of the small lambdas the harness has.
const wrap = (x) => BigInt.asIntN(64, x);
const small = () => BigInt(below(21) - 10);
const big = () => pick([9223372036854775807n, -9223372036854775808n, 4611686018427387904n, -4611686018427387905n, 3037000500n, -3037000500n]);
const intElement = () => below(5) === 0 ? big() : small();
const ints = (max) => Array.from({ length: below(max + 1) }, intElement);
const intList = (xs) => xs.length === 0 ? "none" : xs.join(",");
const predKinds = 5, keyKinds = 5;
// kind 0: x > t, 1: x == t, 2: x < t, 3: x % 3 == t % 3 (a truncated remainder, as Abla's), 4: false
const test = (kind, t, x) => kind === 0 ? x > t : kind === 1 ? x === t : kind === 2 ? x < t : kind === 3 ? x % 3n === t % 3n : false;
// kind 0: x, 1: -x, 2: x * 3 + t, 3: x % 7, 4: t - x (all wrapping)
const key = (kind, t, x) => wrap(kind === 0 ? x : kind === 1 ? -x : kind === 2 ? x * 3n + t : kind === 3 ? x % 7n : t - x);
const intCase = (build) => () => { const xs = ints(9), kind = below(predKinds), t = small(); return [[intList(xs), `${kind}`, `${t}`], build(xs, kind, t)]; };
const keyCase = (build, nonEmpty = false) => () => { const xs = nonEmpty ? [intElement(), ...ints(8)] : ints(8), kind = below(keyKinds), t = small(); return [[intList(xs), `${kind}`, `${t}`], build(xs, kind, t)]; };
const sumOver = (xs) => xs.reduce((total, x) => wrap(total + x), 0n);
const listText = (xs) => `${xs.length}${xs.map((x) => ` ${x}`).join("")}`;
const orNull = (v) => v === undefined ? "null" : `${v}`;
// Strings: kind 0: size > t, 1: size == t, 2: starts with "a", 3: starts with the array's first piece
const stringTest = (kind, t, x, first) => kind === 0 ? BigInt(x.length) > t : kind === 1 ? BigInt(x.length) === t : kind === 2 ? x.startsWith("a") : x.startsWith(first);
const stringCase = (build) => () => { const xs = Array.from({ length: below(7) }, () => text(3)), kind = below(4), t = BigInt(below(4)); return [[xs.length === 0 ? "none" : xs.map(hex).join(","), `${kind}`, `${t}`], build(xs, kind, t, xs.length > 0 ? xs[0].slice(0, 1) : "")]; };
// f64 elements as their signed bits: 0, small and large doubles, no NaN or infinity as an element (a sum may reach one: then "nan" or its bits)
const doubles = () => Array.from({ length: below(8) }, () => pick([0, -0, 0.5, -0.5, 1e308, -1e308, 1.7976931348623157e308, 5e-324, 0.1, 0.2, 0.3, 2 ** 53, 1, -1]));
function lookupIndex(size) {
    return pick([BigInt(below(size + 1)), -1n, BigInt(size), BigInt(size) - 1n,
        -9223372036854775808n, 9223372036854775807n]);
}

Object.assign(ops, {
    arrGetOrNull: () => {
        const values = ints(9);
        const index = lookupIndex(values.length);
        return [[intList(values), I(index)], orNull(values[Number(index)])];
    },
    textGetOrNull: () => {
        const value = text(9, true);
        const index = lookupIndex(value.length);
        const byte = index >= 0n && index < BigInt(value.length) ? value.charCodeAt(Number(index)) : undefined;
        return [[S(value), I(index)], orNull(byte)];
    },
});
Object.assign(ops, {
    arrFilter: intCase((xs, kind, t) => listText(xs.filter((x) => test(kind, t, x)))),
    arrCount: intCase((xs, kind, t) => `${xs.filter((x) => test(kind, t, x)).length}`),
    arrFirstOrNull: intCase((xs, kind, t) => orNull(xs.find((x) => test(kind, t, x)))),
    arrIndexOfFirst: intCase((xs, kind, t) => `${xs.findIndex((x) => test(kind, t, x))}`),
    arrSum: () => { const xs = ints(9); return [[intList(xs)], `${sumOver(xs)}`]; },
    arrSumOf: keyCase((xs, kind, t) => `${sumOver(xs.map((x) => key(kind, t, x)))}`),
    arrMaxOfOrNull: keyCase((xs, kind, t) => xs.length === 0 ? "null" : `${xs.map((x) => key(kind, t, x)).reduce((a, b) => b > a ? b : a)}`),
    arrMinOfOrNull: keyCase((xs, kind, t) => xs.length === 0 ? "null" : `${xs.map((x) => key(kind, t, x)).reduce((a, b) => b < a ? b : a)}`),
    // An empty array stops the program (a panic): maxOf and minOf are run on non-empty arrays.
    arrMaxOf: keyCase((xs, kind, t) => `${xs.map((x) => key(kind, t, x)).reduce((a, b) => b > a ? b : a)}`, true),
    arrMinOf: keyCase((xs, kind, t) => `${xs.map((x) => key(kind, t, x)).reduce((a, b) => b < a ? b : a)}`, true),
    arrSumF: () => { const xs = doubles(); const total = xs.reduce((a, x) => a + x, 0); return [[xs.length === 0 ? "none" : xs.map(doubleBits).join(",")], Number.isNaN(total) ? "nan" : doubleBits(total)]; },
    arrStrFilter: stringCase((xs, kind, t, first) => `${xs.filter((x) => stringTest(kind, t, x, first)).length} ${xs.filter((x) => stringTest(kind, t, x, first)).map(hex).join(" ")}`.trimEnd()),
    arrStrCount: stringCase((xs, kind, t, first) => `${xs.filter((x) => stringTest(kind, t, x, first)).length}`),
    arrStrFirstOrNull: stringCase((xs, kind, t, first) => { const x = xs.find((e) => stringTest(kind, t, e, first)); return x === undefined ? "null" : `some ${hex(x)}`; }),
    arrStrIndexOfFirst: stringCase((xs, kind, t, first) => `${xs.findIndex((x) => stringTest(kind, t, x, first))}`),
});
const names = Object.keys(ops);
const count = Number(countText);
if (mode === "compare") {
    // compare CASES EXPECTED ANSWERS
    const [casesFile, expectedFile, answersFile] = process.argv.slice(3);
    const lines = (f) => fs.readFileSync(f, "utf8").split("\n").slice(0, -1);
    const cases = lines(casesFile), expected = lines(expectedFile), answers = lines(answersFile);
    let differ = 0;
    for (let i = 0; i < cases.length; i++) {
        const want = expected[i], got = answers[i];
        if (want !== got) { differ += 1; if (differ <= 8) console.log(`${cases[i].slice(0, 300)}\tnode ${want}\tabla ${got}`); }
    }
    if (cases.length !== answers.length) { console.log(`${answers.length} answers for ${cases.length} cases`); differ += 1; }
    console.log(differ === 0 ? `all ${cases.length} equal` : `${differ} of ${cases.length} differ`);
    process.exit(differ === 0 ? 0 : 1);
}
if (mode !== "cases" && mode !== "expected") { console.error("usage: node text-differential.mjs cases|expected SEED COUNT, or compare CASES EXPECTED ANSWERS"); process.exit(2); }
for (let i = 0; i < count; i++) {
    const name = names[i % names.length];
    const [args, want] = ops[name]();
    console.log(mode === "cases" ? [name, ...args].join(" ") : want);
}
