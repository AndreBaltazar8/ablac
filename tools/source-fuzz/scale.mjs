// How the compiler's time grows with one hostile shape: node tools/source-fuzz/scale.mjs COMPILER OUTDIR [SECONDS]
// Each family is made at growing sizes; the time of `--emit-llvm` (or the limit) is printed, so a quadratic or worse shape shows.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
const [compiler, outDir, secondsText = "15"] = process.argv.slice(2); const seconds = Number(secondsText);
fs.mkdirSync(outDir, { recursive: true });
const main = "fun main: int = 0\n";
const families = {
  "array literal of ints": (n) => `val a = [${"1, ".repeat(n)}1]\n${main}`,
  "array literal in main": (n) => `fun main: int {\n  val a = [${"1, ".repeat(n)}1]\n  a.size\n}\n`,
  "sum a + a + ...": (n) => `fun main: int {\n  val a = 1\n  return ${"a + ".repeat(n)}a\n}\n`,
  "nested parens a + (": (n) => `fun main: int {\n  val a = 1\n  return ${"a + (".repeat(n)}1${")".repeat(n)}\n}\n`,
  "nested lambdas { x -> ": (n) => `fun main: int {\n  val f = ${"{ x -> ".repeat(n)}1${" }".repeat(n)}\n  return 0\n}\n`,
  "nested ifs": (n) => `fun main: int {\n  return ${"if (1 == 1) ".repeat(n)}1${" else 2".repeat(n)}\n}\n`,
  "nested blocks": (n) => `fun main: int {\n${"{\n".repeat(n)}${"}\n".repeat(n)}  return 0\n}\n`,
  "string interpolation nest": (n) => `fun main: int {\n  val s = ${'"${'.repeat(n)}1${'}"'.repeat(n)}\n  return s.size\n}\n`,
  "generic open <<<": (n) => `fun main: int {\n  val s: ${"array<".repeat(n)}int${">".repeat(n)} = []\n  return 0\n}\n`,
  "many functions": (n) => Array.from({ length: n }, (_, i) => `fun f${i}(x: int): int = x + ${i}\n`).join("") + main,
  "one function, many statements": (n) => `fun main: int {\n  var x = 0\n${"  x = x + 1\n".repeat(n)}  return x\n}\n`,
  "many locals": (n) => `fun main: int {\n${Array.from({ length: n }, (_, i) => `  val v${i} = ${i}\n`).join("")}  return v0\n}\n`,
  "long identifier": (n) => `fun main: int {\n  val ${"q".repeat(n)} = 1\n  return ${"q".repeat(n)}\n}\n`,
  "huge string": (n) => `fun main: int {\n  val s = "${"x".repeat(n)}"\n  return s.size\n}\n`,
  "huge int literal": (n) => `fun main: int {\n  val s = ${"9".repeat(n)}\n  return 0\n}\n`,
  "chained calls .a().a()": (n) => `class C() { fun a(): C = this }\nfun main: int {\n  val c = C()\n  c${".a()".repeat(n)}\n  return 0\n}\n`,
  "nested calls f(f(f(": (n) => `fun f(x: int): int = x\nfun main: int = ${"f(".repeat(n)}1${")".repeat(n)}\n`,
  "array as call argument": (n) => `fun f(x: array<int>): int = x.size\nfun main: int = f([${"1, ".repeat(n)}1])\n`,
  "array typed val": (n) => `fun main: int {\n  val a: array<int> = [${"1, ".repeat(n)}1]\n  return a.size\n}\n`,
  "array of arrays": (n) => `fun main: int {\n  val a = [${"[1], ".repeat(n)}[1]]\n  return a.size\n}\n`,
  "array of strings": (n) => `fun main: int {\n  val a = [${"\"s\", ".repeat(n)}"s"]\n  return a.size\n}\n`,
  "array of calls": (n) => `fun g(x: int): int = x\nfun main: int {\n  val a = [${"g(1), ".repeat(n)}g(1)]\n  return a.size\n}\n`,
  "call with many arguments": (n) => `fun f(x: array<int>): int = 0\nfun main: int = f([0])${"".repeat(n)}\nfun h(${Array.from({ length: n }, (_, i) => `a${i}: int`).join(", ")}): int = 0\n`,
  "string concat chain": (n) => `fun main: int {\n  val s = "a"${" + \"a\"".repeat(n)}\n  return s.size\n}\n`,
  "else-if chain": (n) => `fun main: int {\n  val x = 1\n  return ${"if (x == 0) 1 else ".repeat(n)}2\n}\n`,
  "many fields": (n) => `class C(${Array.from({ length: n }, (_, i) => `val f${i}: int`).join(", ")})\n${main}`,
  "many methods": (n) => `class C() {\n${Array.from({ length: n }, (_, i) => `  fun m${i}(): int = ${i}\n`).join("")}}\n${main}`,
  "many global vals": (n) => Array.from({ length: n }, (_, i) => `val g${i} = ${i}\n`).join("") + main,
  "many classes": (n) => Array.from({ length: n }, (_, i) => `class K${i}(val x: int)\n`).join("") + main,
  "parse error flood: val = 1": (n) => "val = 1\n".repeat(n) + main,
  "parse error flood: ) )": (n) => ") ".repeat(n) + "\n" + main,
  "type error flood": (n) => "fun main: int {\n" + "  val x: int = \"s\"\n".repeat(n) + "  return 0\n}\n",
  "nested arrays [[[": (n) => `fun main: int {\n  val a = ${"[".repeat(n)}${"]".repeat(n)}\n  return 0\n}\n`,
};
Object.assign(families, {});
const sizes = (process.env.SCALE_SIZES ?? "500,2000,8000,32000").split(",").map(Number);
const only = process.env.SCALE_FILTER ? new RegExp(process.env.SCALE_FILTER) : null;
for (const [name, make] of Object.entries(families)) {
  if (only && !only.test(name)) continue;
  const row = [];
  for (const n of sizes) {
    const file = path.join(outDir, "scale.ab"); fs.writeFileSync(file, make(n));
    const start = process.hrtime.bigint();
    const r = spawnSync("prlimit", [`--as=${8 * 1073741824}`, "--", compiler, "--emit-llvm", file], { timeout: seconds * 1000, killSignal: "SIGKILL", maxBuffer: 1 << 30, stdio: ["ignore", "ignore", "pipe"], env: { ...process.env, ABLA_DEBUG: "0" } });
    const s = Number(process.hrtime.bigint() - start) / 1e9;
    const err = (r.stderr ?? "").toString("latin1"); const first = /^error\[(\w+)\]/m.exec(err);
    row.push(`${n}: ${r.error?.code === "ETIMEDOUT" ? `>${seconds}s` : s.toFixed(1) + "s"}${r.signal && r.error?.code !== "ETIMEDOUT" ? " SIGNAL " + r.signal : ""}${r.status ? " exit " + r.status + (first ? " " + first[1] : "") : ""}`);
    if (r.error?.code === "ETIMEDOUT") break;
  }
  console.log(`${name.padEnd(34)} ${row.join("   ")}`);
}
