import fs from "node:fs";
// Also check shortest output for the double and the low 32 bits interpreted as a float.
// Randomized cases for abla/float/fixed's f64Fixed (tests/cases/fixed-differential) with JavaScript's Number#toFixed's answers: a double (as its
// bits, in hex) and a count of decimals (0 to 20), answered by toFixed's text (exact binary value, a tie to the larger magnitude, "-0.00" for a
// small negative, "0.00" for -0, f64Text's text for NaN, the infinities and magnitudes of 1e21 and more). The doubles: any bit pattern, values
// near the ones that round badly (halves, k/2^j, decimal fractions like 1.005, 8.345, 0.000001, numbers next to a power of ten), integers, the
// subnormals, the range's ends and values around 1e21.
//   node fixed-differential.mjs cases SEED COUNT | expected SEED COUNT | compare CASES EXPECTED ANSWERS
const [mode, seedText = "1", countText = "1000"] = process.argv.slice(2);
let seed = Number(seedText) >>> 0 || 1;
const next = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed; };
const below = (n) => next() % n;
const pick = (items) => items[below(items.length)];
const view = new DataView(new ArrayBuffer(8));
const bitsOf = (x) => { view.setFloat64(0, x); return view.getBigUint64(0); };
const fromBits = (b) => { view.setBigUint64(0, b); return view.getFloat64(0); };
const big = () => (BigInt(next()) << 32n) | BigInt(next());
function value() {
    const r = below(12);
    if (r === 0) return fromBits(big());
    if (r === 1) return fromBits(big() & 0x800fffffffffffffn); // subnormal
    if (r === 2) return (below(2000001) - 1000000) / pick([1, 2, 4, 8, 16, 1024, 1 << 20]); // dyadic: exact ties
    if (r === 3) return (below(2000001) - 1000000) / pick([10, 100, 1000, 1e4, 1e5, 1e6, 1e7]); // decimal fractions
    if (r === 4) return pick([1.005, 8.345, 1.45, 2.675, 0.5, 1.5, 2.5, 0.05, 0.005, 0.0005, 1e-7, 1e-10, 1e-20, 123.456, 0.1, 0.2, 0.3, 1e20, 1e21, 999999999999999900000, 5e-324, 1.7976931348623157e308, -0, 0, 0.9999999999999999, 99.995, 0.045]);
    if (r === 5) return fromBits(0x3ff0000000000000n + BigInt(below(1 << 20))) * pick([1, 10, 100, 1e5, 1e10, 1e15, 1e19, 1e20]);
    if (r === 6) return (below(1 << 30) * pick([1, 1e3, 1e6, 1e9, 1e11])); // integers
    if (r === 7) return fromBits(bitsOf(pick([1e21, 1e20, 1e19, 0.5, 1, 100, 1e-5])) + BigInt(below(7)) - 3n);
    if (r === 8) return -Math.abs(value());
    if (r === 9) return pick([NaN, Infinity, -Infinity]);
    return fromBits(big() & 0x7fffffffffffffffn) / pick([1, 1, 1e100, 1e250]) * (below(2) ? 1 : -1);
}
const lines = (f) => fs.readFileSync(f, "utf8").split("\n").slice(0, -1);
if (mode === "compare") {
    const [casesFile, expectedFile, answersFile] = process.argv.slice(3);
    const cases = lines(casesFile), expected = lines(expectedFile), answers = lines(answersFile);
    let differ = 0;
    for (let i = 0; i < cases.length; i++) if (expected[i] !== answers[i]) { differ += 1; if (differ <= 8) console.log(`${cases[i]}\tnode ${expected[i]}\tabla ${answers[i]}`); }
    if (cases.length !== answers.length) { console.log(`${answers.length} answers for ${cases.length} cases`); differ += 1; }
    console.log(differ === 0 ? `all ${cases.length} equal` : `${differ} of ${cases.length} differ`);
    process.exit(differ === 0 ? 0 : 1);
}
if (mode !== "cases" && mode !== "expected") { console.error("usage: node fixed-differential.mjs cases|expected SEED COUNT, or compare CASES EXPECTED ANSWERS"); process.exit(2); }
const count = Number(countText);
for (let i = 0; i < count; i++) {
    const x = value(), d = below(21);
    // The decimals are drawn after the value; both modes draw the same stream.
    const bits = bitsOf(x);
    const widened = view.getFloat32(4); // Low 32 bits of the big-endian pattern.
    console.log(mode === "cases" ? `${bits.toString(16)} ${d}` : `${x.toFixed(d)} ${x} ${widened}`);
}
