import fs from "node:fs";
// Randomized cases for the checked accessors of NativeByteBuffer, NativeView and FileMap (tests/cases/native-view-differential) with the
// answers of a DataView over a Uint8Array (little-endian, the byte order of every target): a case is a memory kind, its bytes, and a list of
// operations; the answer is each operation's result and the final bytes. Abla's rule where it differs from a DataView: a load outside
// the memory reads 0 (a DataView throws), a store outside it returns false and writes nothing, the range check is offset <= size - width
// for any offset (also near 2^63, where offset + width would wrap), a store keeps the low 16 or 32 bits of its value, and a float is
// compared by its bits (a NaN's payload included). Kinds: buf (a NativeByteBuffer), view (a NativeView over one), closed (a closed buffer:
// loads read 0, stores return false), map (a FileMap over the bytes in a file: loads only, a store is not offered, so stores are left out).
//   node native-view-differential.mjs cases SEED COUNT | expected SEED COUNT | compare CASES EXPECTED ANSWERS
const [mode, seedText = "1", countText = "1000"] = process.argv.slice(2);
let seed = Number(seedText) >>> 0 || 1;
const next = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed; };
const below = (n) => next() % n;
const pick = (items) => items[below(items.length)];
const big = () => (BigInt(next()) << 32n) | BigInt(next());
const huge = ["9223372036854775807", "9223372036854775806", "9223372036854775805", "-9223372036854775807", "4294967296", "4294967295", "-1", "-2", "-8"];
const widths = { u8: 1, u16: 2, u32: 4, i32: 4, i64: 8, f32: 4, f64: 8 };
function offset(size) {
    const r = below(10);
    if (r < 6) return `${below(size + 4) - 2}`;
    if (r < 8) return `${Math.max(0, size - pick([1, 2, 4, 8, 3, 7]))}`; // the last full word, and one past it
    return pick(huge);
}
const inside = (off, size, width) => { const o = BigInt(off); return o >= 0n && o <= BigInt(size - width); };
function makeCase() {
    const kind = pick(["buf", "buf", "view", "view", "closed", "map"]);
    const size = pick([0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 17, 31, 32, 33, 64]);
    const mem = new Uint8Array(size);
    for (let i = 0; i < size; i++) mem[i] = below(256);
    const initial = Buffer.from(mem).toString("hex") || "-";
    const dv = new DataView(mem.buffer);
    const live = kind !== "closed";
    const ops = [], answers = [];
    const n = 1 + below(8);
    for (let i = 0; i < n; i++) {
        const storing = kind === "buf" || kind === "view" || kind === "closed";
        const isStore = storing && below(2) === 0;
        const type = pick(Object.keys(widths));
        const off = offset(size), w = widths[type], ok = live && inside(off, size, w);
        if (!isStore) {
            ops.push(`L${type}:${off}`);
            if (!ok) { answers.push(type === "f32" || type === "f64" ? "0" : "0"); continue; }
            const o = Number(off);
            let v;
            if (type === "u8") v = BigInt(dv.getUint8(o));
            else if (type === "u16") v = BigInt(dv.getUint16(o, true));
            else if (type === "u32") v = BigInt(dv.getUint32(o, true));
            else if (type === "i32") v = BigInt(dv.getInt32(o, true));
            else if (type === "i64") v = dv.getBigInt64(o, true);
            else if (type === "f32") v = BigInt(dv.getUint32(o, true));
            else v = dv.getBigInt64(o, true);
            answers.push(`${v}`);
        } else {
            // Stores: u8 (store), u16, u32 (also i32), i64, f32 and f64 by bits.
            const stype = type === "i32" ? "u32" : type;
            let value, apply;
            if (stype === "f32") { value = BigInt(below(2) ? next() : pick([0x7fc00000, 0x7f800001, 0xff800000, 0x80000000, 0x3fc00000])); apply = (o) => dv.setUint32(o, Number(value), true); }
            else if (stype === "f64") { value = BigInt.asIntN(64, below(2) ? big() : pick([0x7ff8000000000000n, 0x7ff0000000000001n, 0xfff0000000000000n, 0x8000000000000000n, 0x3ff8000000000000n])); apply = (o) => dv.setBigInt64(o, value, true); }
            else if (stype === "i64") { value = BigInt.asIntN(64, big()); if (value === -(2n ** 63n)) value += 1n; apply = (o) => dv.setBigInt64(o, value, true); }
            else if (stype === "u32") { value = BigInt.asIntN(48, big()); apply = (o) => dv.setUint32(o, Number(BigInt.asUintN(32, value)), true); }
            else if (stype === "u16") { value = BigInt.asIntN(48, big()); apply = (o) => dv.setUint16(o, Number(BigInt.asUintN(16, value)), true); }
            else { value = BigInt(below(512) - 128); apply = (o) => dv.setUint8(o, Number(BigInt.asUintN(8, value))); }
            const w2 = widths[stype];
            const ok2 = live && inside(off, size, w2);
            ops.push(`S${stype}:${off}:${value}`);
            if (ok2) apply(Number(off));
            answers.push(ok2 ? "true" : "false");
        }
    }
    const bytes = Buffer.from(mem).toString("hex") || "-";
    return { line: `${kind} ${size} ${initial} ${ops.join(" ")}`, want: `${answers.join(" ")} ${bytes}` };
}
const lines = (f) => fs.readFileSync(f, "utf8").split("\n").slice(0, -1);
if (mode === "compare") {
    const [casesFile, expectedFile, answersFile] = process.argv.slice(3);
    const cases = lines(casesFile), expected = lines(expectedFile), answers = lines(answersFile);
    let differ = 0;
    for (let i = 0; i < cases.length; i++) if (expected[i] !== answers[i]) { differ += 1; if (differ <= 8) console.log(`${cases[i].slice(0, 300)}\tnode ${expected[i]}\tabla ${answers[i]}`); }
    if (cases.length !== answers.length) { console.log(`${answers.length} answers for ${cases.length} cases`); differ += 1; }
    console.log(differ === 0 ? `all ${cases.length} equal` : `${differ} of ${cases.length} differ`);
    process.exit(differ === 0 ? 0 : 1);
}
if (mode !== "cases" && mode !== "expected") { console.error("usage: node native-view-differential.mjs cases|expected SEED COUNT, or compare CASES EXPECTED ANSWERS"); process.exit(2); }
const count = Number(countText);
for (let i = 0; i < count; i++) {
    const c = makeCase();
    console.log(mode === "cases" ? c.line : c.want);
}
