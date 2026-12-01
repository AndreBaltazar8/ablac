// The random patterns and texts of tools/regex-node (shared by differential.mjs and literal.mjs): makeCases(count, seed) gives {p, texts[4]} with a third of the patterns damaged.
let seed = 1n;
const rnd = (n) => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number((seed >> 33n) % BigInt(n)); };
const pick = (a) => a[rnd(a.length)];
const literals = ["a", "b", "c", "x", "0", "_", "-", "é", "😀", "ß", " "];
const classes = ["[abc]", "[^a]", "[a-c0-9]", "[^\\d]", "[\\w-]", "[é-ü]", "[😀a]", "[\\s\\d]", "[a-cx-z]", "[^\\n]", "[.]"];
const escapes = ["\\d", "\\w", "\\s", "\\D", "\\W", "\\S", "\\n", "\\t", "\\.", "\\x41", "\\u00e9"];
let groupNames = 0;
function gen(depth, ctx) {
  const alt = rnd(10) < 2 && depth > 0 ? 1 + rnd(3) : 0;
  const branches = [];
  for (let b = 0; b <= alt; b++) {
    const items = 1 + rnd(4); let s = "";
    for (let i = 0; i < items; i++) s += item(depth, ctx);
    branches.push(s);
  }
  return branches.join("|");
}
function item(depth, ctx) {
  const r = rnd(20); let atom, repeatable = true;
  if (r < 7) atom = pick(literals);
  else if (r < 9) atom = ".";
  else if (r < 12) atom = pick(classes);
  else if (r < 14) atom = pick(escapes);
  else if (r < 16) { atom = pick(["^", "$", "\\b", "\\B"]); repeatable = false; }
  else if (depth < 3) {
    const kind = rnd(4);
    if (kind === 0) { ctx.captures++; atom = `(${gen(depth + 1, { ...ctx, inLoop: ctx.inLoop })})`; }
    else if (kind === 1) { ctx.captures++; atom = `(?<g${groupNames++}>${gen(depth + 1, ctx)})`; }
    else atom = `(?:${gen(depth + 1, ctx)})`;
  } else atom = pick(literals);
  if (!repeatable || rnd(10) >= 4) return atom;
  const q = pick(["*", "+", "?", "{2}", "{1,3}", "{0,2}", "{2,}", "*?", "+?", "??", "{1,2}?"]);
  return atom + q;
}
// does the pattern put a capturing group inside a repetition that can run twice (or a nullable loop)?
export const groupInLoop = (p) => /\((?!\?:)[^()]*\)[*+]|\((?!\?:)[^()]*\)\{(?!1\}|0,1\}|,1\})/.test(p) || /\)[*+{]/.test(p) && /\((?!\?:)/.test(p);
export function damage(p) {
  const kind = rnd(5), at = rnd(p.length + 1), chars = [...p]; const i = Math.min(at, chars.length);
  if (kind === 0) chars.splice(i, 1);
  else if (kind === 1) chars.splice(i, 0, chars[i] ?? "a");
  else if (kind === 2 && chars.length > 1) { const j = Math.min(i + 1, chars.length - 1); [chars[i], chars[j]] = [chars[j], chars[i]]; }
  else chars.splice(i, 0, pick(["(", ")", "[", "]", "{", "}", "*", "+", "?", "|", "\\", "^", "$", "{2,1}", "(?", "(?=", "(?<", "\\1", "\\k<x>", "(?i)", "**", "+?+", "[b-a]", "\\p{L}", "\\c", "{", "\\_", "\\-"]));
  return chars.join("");
}
const alphabet = ["a", "b", "c", "x", "0", "_", "-", "é", "😀", "ß", " ", "\n", "A", "5", ".", "\t"];
const text = () => { const n = rnd(18); let s = ""; for (let i = 0; i < n; i++) s += pick(alphabet); return s; };
export function makeCases(count, seedValue) {
  seed = BigInt(seedValue);
  const cases = [];
  for (let i = 0; i < count; i++) {
    const ctx = { captures: 0, inLoop: false }; groupNames = 0;
    let p = gen(0, ctx); if (rnd(3) === 0) p = damage(p); if (rnd(12) === 0) p = damage(p);
    const t = []; for (let k = 0; k < 4; k++) t.push(text());
    cases.push({ p, texts: t });
  }
  return cases;
}
