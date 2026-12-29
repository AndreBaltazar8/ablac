// Regenerate with node tools/gen-f64-powers.mjs --write.
// Each entry is floor(10^q * 2^(127 - floor(log2(10^q)))).
// Use integer arithmetic even for the subnormal and overflow boundaries.
import { readFileSync, writeFileSync } from "node:fs";

const source = new URL("../stdlib/abla/float/text/entry.ab", import.meta.url);
const text = readFileSync(source, "utf8");
const bytes = Buffer.alloc(667 * 16);
for (let q = -342; q <= 324; ++q) {
    const exponent = (q * 217706) >> 16;
    const numerator = 10n ** BigInt(Math.max(q, 0)) << BigInt(Math.max(127 - exponent, 0));
    const denominator = 10n ** BigInt(Math.max(-q, 0)) << BigInt(Math.max(exponent - 127, 0));
    const value = numerator / denominator;
    // This also checks the fixed-point log2 estimate for every exponent.
    if ((value >> 127n) !== 1n) throw new Error(`un-normalized power at ${q}`);
    const offset = (q + 342) * 16;
    bytes.writeBigUInt64LE(value >> 64n, offset);
    bytes.writeBigUInt64LE(BigInt.asUintN(64, value), offset + 8);
}
// Verify the formatter’s floor(log10(2^e)) and table range with exact ratios.
for (let e = -1076; e <= 969; ++e) {
    const k = (e * 78913) >> 18;
    const a = 10n ** BigInt(Math.max(-k, 0)) << BigInt(Math.max(e, 0));
    const b = 10n ** BigInt(Math.max(k, 0)) << BigInt(Math.max(-e, 0));
    if (a < b || a >= 10n * b || -k < -342 || -k > 324) throw new Error(`bad decimal scale at ${e}`);
}
const literal = Array.from(bytes, b => "\\x" + b.toString(16).padStart(2, "0")).join("");
const pattern = /^private fun f64ParsePowers\(\): string = ".*"$/m;
if (!pattern.test(text)) throw new Error("missing f64ParsePowers");
const updated = text.replace(pattern, `private fun f64ParsePowers(): string = "${literal}"`);
if (process.argv[2] === "--write") writeFileSync(source, updated);
else if (updated !== text) throw new Error("regenerate f64ParsePowers");
