// Decimal texts with exponents that are long, large, signed, written with leading zeros or beyond an int, and what Node's Number() reads
// from them (tools/test-float-exponent-differential.sh compares f64Parse with it, bit for bit).
//   node tools/fuzz/float-exponent-differential.mjs cases [seed]     one text per line
//   node tools/fuzz/float-exponent-differential.mjs expected [seed]  the f64 bits Number() reads, one per line (signed decimal, as f64ToBits)
// Every text is in f64Parse's grammar: an optional sign, digits with at most one ".", an optional exponent.
import { argv } from "node:process";

const mode = argv[2];
const seed = Number(argv[3] ?? 1);
let state = (seed * 2654435761) >>> 0 || 1;
const random = () => { state ^= state << 13; state >>>= 0; state ^= state >>> 17; state ^= state << 5; state >>>= 0; return state / 4294967296; };
const below = (n) => Math.floor(random() * n);

const cases = [];
const zeros = (n) => "0".repeat(n);
// An exponent that exactly cancels the digits around it, around the old limit of 100000 and at a million digits: the value is 1, 10 or 0.1.
for (const n of [0, 1, 9, 99, 999, 9999, 99998, 99999, 100000, 100001, 150000, 999999, 1000000]) {
    for (const shift of [-1, 0, 1]) {
        const e = n + 1 + shift;
        cases.push(`0.${zeros(n)}1e${e}`);
        cases.push(`1${zeros(n)}e-${n + shift}`);
        cases.push(`-0.${zeros(n)}5e+${e}`);
        cases.push(`1${zeros(n)}.${zeros(n)}1E-${n + shift}`);
    }
}
// Exponents with many leading zeros, and exponents longer than an int, in both directions and on zero.
for (const lead of [0, 1, 5, 18, 19, 20, 40, 400]) {
    for (const digits of ["0", "1", "2", "9", "308", "309", "323", "324", "325", "400", "999999999999", "9223372036854775807", "9223372036854775808", "99999999999999999999", "100000000000000000000000000000"]) {
        const e = zeros(lead) + digits;
        cases.push(`1e${e}`, `1e+${e}`, `1e-${e}`, `-1e${e}`, `2.5e-${e}`, `0e${e}`, `0.0e-${e}`, `123456789012345678901234567890e-${e}`);
    }
}
// Random texts: 1 to 60 digits, a point somewhere or nowhere, and exponents of 0 to 25 digits, often with leading zeros.
for (let i = 0; i < 400; i++) {
    const count = 1 + below(60);
    let digits = "";
    for (let d = 0; d < count; d++) digits += String(below(10));
    const point = below(count + 2) - 1;
    if (point >= 0 && point <= count) digits = digits.slice(0, point) + "." + digits.slice(point);
    if (digits === "." ) digits = "0.";
    const sign = random() < 0.25 ? "-" : random() < 0.1 ? "+" : "";
    let text = sign + digits;
    if (random() < 0.85) {
        const wide = random() < 0.3;
        let exp = wide ? Array.from({ length: 1 + below(25) }, () => String(below(10))).join("") : String(below(700));
        if (random() < 0.4) exp = zeros(below(30)) + exp;
        text += (random() < 0.5 ? "e" : "E") + (random() < 0.4 ? "-" : random() < 0.3 ? "+" : "") + exp;
    }
    cases.push(text);
}

// Check every power in the binary64 table, on both sides of the 19-digit prefix limit.
for (let q = -342; q <= 308; ++q) {
    for (const digits of ["100000000000000001", "999999999999999999", "1234567890123456789", "9999999999999999999", "99999999999999999999"]) {
        cases.push(digits + "e" + q);
    }
}
// Halfway integers of both parities, the zero/subnormal boundary and the overflow boundary.
cases.push("9007199254740993", "9007199254740995", "-0e-333",
    "2.4703282292062327208e-324", "2.4703282292062327209e-324",
    "1.7976931348623158e308", "1.7976931348623159e308");

// A text outside f64Parse's grammar (a shift that made an exponent negative twice) is not a case.
const grammar = /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/;
for (let i = cases.length - 1; i >= 0; i--) if (!grammar.test(cases[i])) cases.splice(i, 1);

if (mode === "cases") {
    process.stdout.write(cases.join("\n") + "\n");
} else if (mode === "expected") {
    const view = new DataView(new ArrayBuffer(8));
    const lines = cases.map((text) => { view.setFloat64(0, Number(text)); return view.getBigInt64(0).toString(); });
    process.stdout.write(lines.join("\n") + "\n");
} else {
    console.error("usage: float-exponent-differential.mjs cases|expected [seed]");
    process.exit(2);
}
