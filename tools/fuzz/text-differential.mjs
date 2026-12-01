// Randomized cases for abla/text's byte and UTF-8 functions (tests/cases/text-differential), with the results Node gives for
// them. Abla strings are bytes; a byte string here is a JavaScript string of latin1 characters (one per byte), so String's
// own split, indexOf, lastIndexOf, includes, startsWith, endsWith and replaceAll answer the byte-level questions, and
// TextDecoder (fatal) and String.fromCodePoint the UTF-8 ones. Where Abla documents its own rule for an edge (an empty
// separator or `old`, `from` past the end, ASCII-only whitespace and case), the reference follows that rule, named below.
//   node text-differential.mjs cases SEED COUNT   one case per line: "<op> <args>" (strings as hex, "-" when empty, ints decimal)
//   node text-differential.mjs expected SEED COUNT   the answer for each of those cases, in the format main.ab prints
// Output formats: a string as hex ("-" when empty), an int in decimal, a bool as true/false, a string array as its size then
// each piece's hex, Utf8Info as "<valid> <codePoints> <errorOffset>". join's parts are one argument: "none", or each piece's hex
// ("-" when empty) separated by commas.
const [mode, seedText = "1", countText = "1000"] = process.argv.slice(2);
let seed = Number(seedText) >>> 0 || 1;
const next = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed; };
const below = (n) => next() % n;
const pick = (items) => items[below(items.length)];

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
const decoder = new TextDecoder("utf-8", { fatal: true });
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
const names = Object.keys(ops);
const count = Number(countText);
if (mode !== "cases" && mode !== "expected") { console.error("usage: node text-differential.mjs cases|expected SEED COUNT"); process.exit(2); }
for (let i = 0; i < count; i++) {
    const name = names[i % names.length];
    const [args, want] = ops[name]();
    console.log(mode === "cases" ? [name, ...args].join(" ") : want);
}
