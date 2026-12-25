// A differential fuzzer for the region checker. A program makes values inside `region { }` and sends them through random routes (identity and generic
// functions, constructors with positional and named arguments, array literals, locals, lambdas, methods of made and outer objects, interface values, helper
// chains of 0 to 3 calls) to random sinks: module values that outlive the region (a string held by an outer object, an array, a map, a box, a callback
// list) or objects that die with it. The compiler either refuses it (`region.*`) or builds it:
//   - A program it builds is run twice with the region block and a plain block (`plain { }`, nothing freed) in its place, each with and without
//     ABLA_GC_STRESS=1, after a churn that allocates over what the region freed; the outputs (the state of every module value) must be equal, and the
//     program must not crash. A difference or a crash is a hole: the checker accepted something unsound.
//   - A program it refuses is logged with what the generator knew about it: `leak` is true when a region-made value is stored in a module value (the
//     checker is right to refuse it) and false when every sink is an object of the region itself (a refusal is then over-refusal).
// A shape statement (shape:holder-setter, shape:map, shape:lambda-param, shape:field-helper, shape:generic-helper, shape:setter-helper,
// shape:stored-lambda, shape:ext-setter; via:param or via:inline) is added to about
// 60% of programs from a stream of its own; FUZZ_SHAPES=0 leaves it out, FUZZ_ONLY_SHAPES=1 makes each program that statement alone.
// FUZZ_CAPTURES=1 selects chains of calls that read or write a captured object from a noescape callback.
// FUZZ_PAIRS=1 compares a direct access and its transformation, each as a read and a retaining store.
// COUNT counts quartets. Replay either disagreement with FUZZ_PAIRS=1 FUZZ_FIRST=index and COUNT 1.
// FUZZ_KNOWN=file: lines of feature names (`sink:sink-array`) of holes already reported: a finding whose features include one is counted as `known`
// and does not fail the run (tools/region-fuzz/known-holes.txt, which the suite uses). FUZZ_AVOID=feature leaves a route out of the generator (the
// `sink:sink-array` route replaced by `sks.append`) so a run can look past a known hole.
// Usage: node tools/region-fuzz/fuzz.mjs COMPILER SEED COUNT OUTDIR [SECONDS]
// Offline and seeded: program N of a seed is a function of (seed, N) alone (`FUZZ_FIRST=N`, COUNT 1 repeats it); it builds only local sources, with
// a private HOME and package cache. Writes OUTDIR/summary.json, OUTDIR/refused.tsv (index, leak, error code, route features), and each hole as
// OUTDIR/hole-<n>.ab with its seed and index in OUTDIR/findings.txt.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const [compiler, seedText, countText, outDirArg, secondsText = "60"] = process.argv.slice(2);
if (!compiler || !seedText || !countText || !outDirArg) { console.error("usage: fuzz.mjs COMPILER SEED COUNT OUTDIR [SECONDS]"); process.exit(2); }
const seed = Number(seedText), count = Number(countText), seconds = Number(secondsText);
const outDir = path.resolve(outDirArg);
fs.mkdirSync(outDir, { recursive: true });
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");

function stream(a) { return () => { a |= 0; a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

// The fixed part: types, module values and helpers, as in tests/cases/region-stores/ (a value 40 bytes long does not fit the inline string form).
const PRELUDE = `import "abla/io"
fun made(n: int): string = "m" + "\${n}" + "-padding-to-leave-any-inline-string-form"
class GrowText(var items: string) {
    fun grow(w: string): void {
        this.items = this.items + w
        return
    }
}
class Box<T>(var v: T) {
    fun set(x: T): void { this.v = x
        return }
}
class Node(var next: Node?, var s: string) {
    fun setS(x: string): void { this.s = this.s + x
        return }
}
interface Sink {
    fun push(w: string): void
    fun get(): string
}
class Store(var items: string) : Sink {
    fun push(w: string): void { this.items = this.items + w
        return }
    fun get(): string = this.items
}
interface Hub { fun sink(): Sink }
class MyHub(val s: Sink) : Hub { fun sink(): Sink = this.s }
class Wrap(val inner: Sink)
class Pool(val s: Sink) { fun get(): Sink = this.s }
class Holder(var inner: Sink?) { fun set(s: Sink): void { this.inner = s
        return } }
class Picker() {
    fun pick(a: Sink, b: Sink): Sink = b
    fun pickA(a: Sink, b: Sink): Sink = a
    fun pickS(a: string, b: string): string = b
}
val st = Store(made(0))
val sks: array<Sink> = [st]
val gbox = Box<string>(made(0))
val gbg = Box<GrowText>(GrowText(made(0)))
val gn = Node(Node(null, made(0)), made(0))
val gm: Map<string, Sink> = Map()
val gstrs: array<string> = [made(0)]
val gcbs: array<(string) -> void> = []
val ghold = Holder(null)
fun <T> add(var a: array<T>, x: T): void { a.append(x)
    return }
fun <T> store(var b: Box<T>, x: T): void { b.set(x)
    return }
fun <T> pass(x: T): T = x
fun <T> box(x: T): Box<T> = Box<T>(x)
fun <T> plain(f: () -> T): T = f()
fun toSink(s: Sink): Sink = s
fun ida(x: Sink): Sink = idb(x)
fun idb(x: Sink): Sink = x
fun each(xs: array<Sink>, f: (Sink) -> void): void { for (s in xs) f(s)
    return }
fun pushInto(x: Wrap, w: string): void { x.inner.push(w)
    return }
fun pushHeld(x: Holder, w: string): void { x.inner?.push(w)
    return }
fun setInto(var h: Holder, x: Sink): void { h.inner = x
    return }
fun appendTo(var xs: array<Sink>, x: Sink): void { xs.append(x)
    return }
fun <T> setBox(var b: Box<T>, x: T): void { b.set(x)
    return }
fun Holder.put(x: Sink): void { this.inner = x
    return }
interface Setter {
    fun put(x: Sink): void
    fun fire(w: string): void
}
class HSet(var inner: Sink?) : Setter {
    fun put(x: Sink): void { this.inner = x
        return }
    fun fire(w: string): void { this.inner?.push(w)
        return }
}
class FH(val f: (Sink) -> void)
// (A method that stores the argument and writes through it, written four ways: in the class, an interface's default, an overload of a
// setter's name, an extension.)
class Adopter(var inner: Sink?) { fun adopt(s: Sink, w: string): void { this.inner = s
        s.push(w)
        return } }
interface Adopts { fun adopt2(s: Sink, w: string): void { s.push(w)
        return } }
class Hd(var inner: Sink?) : Adopts
class Ov(var inner: Sink?) {
    fun set(s: Sink): void { this.inner = s
        return }
    fun set(s: Sink, w: string): void { s.push(w)
        return }
}
fun Holder.adopt3(s: Sink, w: string): void { this.inner = s
    s.push(w)
    return }
fun mkPusher(w: string): (Sink) -> void = { x: Sink -> x.push(w) }
`;

// A separate stream so existing seeds still replay. The callback closes over a receiver
// outside the region, and a chain of helpers either reads it or stores the argument there.
function captureCase(index, route) {
  const rand = stream(seed ^ Math.imul(index + 1, 0x9e3779b1));
  const depth = route?.depth ?? 1 + Math.floor(rand() * 3);
  const method = route?.method ?? rand() < 0.5;
  const stored = route?.stored ?? (index % 4 === 2);
  const leak = route?.leak ?? (index % 4 !== 3);
  const target = leak ? "var box" : "box";
  const action = (receiver) => leak ? `${receiver}.items.append(x); x.text.size` : `${receiver}.items.size + x.text.size`;
  const helpers = [];
  for (let i = 0; i < depth; i++) {
    const invoke = i ? `step${i - 1}(box, x)` : method ? "box.put(x)" : action("box");
    helpers.push(`fun step${i}(${target}: Box, x: Item): int { ${invoke} }`);
  }
  const receiver = route?.alias ? "local" : "box";
  const call = depth ? `step${depth - 1}(${receiver}, x)` : method ? `${receiver}.put(x)` : action(receiver);
  const callback = `{ x: Item -> ${route?.alias ? "val local = box; " : ""}${call} }`;
  // A local inferred from a plain lambda has no noescape guarantee. Carry
  // the checked contract into the local before calling it indirectly.
  const entry = route && stored ? "via" : "invoke";
  if (entry === "via") helpers.push(`fun via(f: FnNoEscape(Item) -> int): int {
    val save = f
    invoke({ x: Item -> save(x) })
}`);
  const common = (block) => `import "abla/io"
fun <T> plain(f: () -> T): T = f()
class Item(val text: string)
class Box(val items: array<Item>) {
    fun put(x: Item): int { ${action("this")} }
}
${helpers.join("\n")}
fun invoke(f: FnNoEscape(Item) -> int): int = ${block} { f(Item("request-${route?.word ?? index}-padding-to-leave-any-inline-string-form")) }
fun bench(${target}: Box): int {
    ${stored && !route ? `val save = ${callback}\n    invoke({ x: Item -> save(x) })` : `${entry}(${callback})`}
}
fun main {
    val box = Box([])
    val n = bench(box)
    println("$n")
    for (item in box.items) println(item.text)
}
`;
  return { region: common("region"), plain: common("plain"), leak, entry,
    features: ["shape:captured-receiver", ...(route ? [route.form, leak ? "store" : "read", route.alias ? "alias" : "receiver"] : []),
      method ? "method" : "function", `depth:${depth}`, stored ? "stored" : "inline"] };
}

// Only the route changes. Both boxes outlive invoke, both Items are made in its
// region. Check the direct form too, even when replay starts at a single index.
function* pairedCases(index) {
  const rand = stream(seed ^ Math.imul(index + 1, 0x9e3779b1));
  const word = "x".repeat(1 + Math.floor(rand() * 64));
  const transformed = {
    form: "transformed", method: !!(index & 1), stored: !!(index & 2), alias: !!(index & 4),
    depth: index % 8 === 1 ? 0 : 1 + Math.floor(rand() * 3),
  };
  for (const leak of [true, false]) {
    const direct = captureCase(index, { form: "direct", word, leak, depth: 0, method: false, stored: false });
    yield direct;
    // A shared reference catches a transformation that changes both executions alike.
    yield { ...captureCase(index, { ...transformed, word, leak }), plain: direct.plain };
  }
}

function build(index) {
  if (process.env.FUZZ_CAPTURES === "1") return captureCase(index);
  const rand = stream((seed * 1000003 + index) | 0);
  const pick = (n) => Math.floor(rand() * n), one = (a) => a[pick(a.length)];
  const features = new Set();
  let tmp = 0;
  const stmts = [];
  const helpers = [];
  // A string made in the region (true) or a literal (false).
  const str = (depth) => {
    const base = rand() < 0.15 ? ["\"lit\"", false] : [one(["w", "made(7)", "(w + \"x\")", "(\"p\" + w)"]), true];
    let [e, region] = base;
    for (let i = 0; i < depth; i++) {
      const r = pick(9);
      if (r === 0) { e = `pass(${e})`; features.add("pass"); }
      else if (r === 1) { e = `box(${e}).v`; features.add("box"); }
      else if (r === 2) { e = `[${e}][0]`; features.add("array-literal"); }
      else if (r === 3) { e = `Node(null, ${e}).s`; features.add("constructor"); }
      else if (r === 4) { e = `Node(s = ${e}, next = null).s`; features.add("named-constructor"); }
      else if (r === 5) { const t = `t${tmp++}`; stmts.push(`val ${t} = ${e}`); e = t; features.add("local"); }
      else if (r === 6) { e = `(if (w.size > 0) ${e} else "z")`; features.add("if"); }
      else if (r === 7) { e = `Picker().pickS("q", ${e})`; features.add("method-result"); }
      else { const t = `f${tmp++}`; stmts.push(`val ${t} = { y: string -> y }`); e = `${t}(${e})`; features.add("lambda"); }
    }
    return [e, region];
  };
  // A Sink made in the region, or the outer `st`, sent through routes that keep which it is: returns [expression, is it the outer `st`].
  const sink = (depth) => {
    let e, outer;
    if (pick(4) === 0) { e = "st"; outer = true; }
    else { const [x] = str(pick(2)); e = `Store(${x})`; outer = false; }
    for (let i = 0; i < depth; i++) {
      const r = pick(10);
      if (r === 0) { e = `pass(${e})`; features.add("pass"); }
      else if (r === 1) { e = `Wrap(${e}).inner`; features.add("constructor"); }
      else if (r === 2) { e = `Pool(${e}).get()`; features.add("method-result"); }
      else if (r === 3) { e = `ida(${e})`; features.add("function"); }
      else if (r === 4) { e = `[${e}][0]`; features.add("array-literal"); }
      else if (r === 5) { e = `MyHub(${e}).sink()`; features.add("interface"); }
      else if (r === 6) { const [x] = str(0); e = `Picker().pick(${pick(2) ? "st" : `Store(${x})`}, ${e})`; features.add("method-result"); }
      else if (r === 7) { const other = pick(2) === 0; const [x] = str(0); e = `Picker().pickA(${e}, ${other ? "st" : `Store(${x})`})`; if (other === false) {} features.add("method-result-first"); }
      else if (r === 8) { const t = `k${tmp++}`; stmts.push(`val ${t} = ${e}`); e = t; features.add("local"); }
      else { const t = `g${tmp++}`; stmts.push(`val ${t} = { z: Sink -> z }`); e = `${t}(${e})`; features.add("lambda"); }
    }
    return [e, outer];
  };
  // A statement that stores a string: returns [source, leak].
  const stringSink = (x, region) => {
    const r = pick(14);
    // `leak` is whether region memory ends up in a module value. A method that builds text from what it holds and what it is given (`st.push`,
    // `gn.setS`, `grow`), an object made here (`Store(x)`), a closure and `each`'s push keep region memory even when `x` is a literal;
    // `store` and an array's `append` keep `x` itself, so they leak only when `x` is region text.
    const leak = region;
    switch (r) {
      case 0: features.add("sink:method"); return [`st.push(${x})`, true];
      case 1: features.add("sink:generic-box"); return [`store(gbox, ${x})`, leak];
      case 2: features.add("sink:array-append"); return [`gstrs.append(${x})`, leak];
      case 3: features.add("sink:node-method"); return [`gn.setS(${x})`, true];
      case 4: features.add("sink:nested-method"); return [`gbg.v.grow(${x})`, true];
      case 5: features.add("sink:generic-array"); return [`add(gstrs, ${x})`, leak];
      case 6: features.add("sink:map"); return [`gm.set("k${pick(3)}", toSink(Store(${x})))`, true];
      case 7: features.add("sink:sink-array"); return [process.env.FUZZ_AVOID === "sink:sink-array" ? `sks.append(toSink(Store(${x})))` : `add(sks, toSink(Store(${x})))`, true];
      case 8: features.add("sink:closure"); return [`gcbs.append({ y: string -> st.push(${x} + y) })`, true];
      case 9: features.add("local-sink"); return [`Store("loc").push(${x})`, false];
      case 10: features.add("local-sink"); { const t = `l${tmp++}`; return [`val ${t} = Node(null, "x")\n    ${t}.setS(${x})`, false]; }
      case 11: features.add("local-sink"); { const t = `a${tmp++}`; return [`val ${t}: array<string> = []\n    ${t}.append(${x})`, false]; }
      case 12: features.add("sink:helper"); { const [call, hl] = helperChain(); helpers.push(...hl); return [`${call}(${x})`, leak]; }
      default: features.add("sink:each"); return [`each(sks, { s: Sink -> s.push(${x}) })`, true];
    }
  };
  // A helper chain of 0 to 3 functions around a string sink: returns [name of the first, its definitions].
  const helperChain = () => {
    const depth = pick(4);
    const defs = []; const names = [];
    for (let i = 0; i <= depth; i++) names.push(`h${tmp++}`);
    for (let i = 0; i <= depth; i++) {
      const last = i === depth;
      let body;
      if (!last) {
        const next = names[i + 1];
        body = one([`${next}(x)`, `${next}(pass(x))`, `${next}(x = x)`, `val c = { y: string -> ${next}(y) }\n    c(x)`, `${next}(Node(null, x).s)`]);
      } else {
        body = one(["st.push(x)", "gstrs.append(x)", "store(gbox, x)", "gn.setS(x)", "add(gstrs, x)"]);
      }
      defs.push(`fun ${names[i]}(x: string): void {\n    ${body}\n    return\n}`);
    }
    features.add(`chain${depth}`);
    return [names[0], defs];
  };
  // A shape statement (FUZZ_SHAPES=0 leaves it out), from a stream of its own so the statements above are those of the seed
  // without it: a Sink, the outer `st` or one made in the region, reaches a push of the region's string through a holder's
  // setter, a local Map, a lambda's parameter or a helper that pushes into a field of its argument, written in run or in a
  // helper `go(s: Sink, w: string)` that run calls. leak: the Sink is `st` (the push stores a region string in it).
  const shape = () => {
    const srand = stream((seed * 1000033 + index * 7919 + 17) | 0);
    const spick = (n) => Math.floor(srand() * n), sone = (a) => a[spick(a.length)];
    const only = process.env.FUZZ_ONLY_SHAPES === "1";
    if (process.env.FUZZ_SHAPES === "0" || (srand() < 0.4 && !only)) return null;
    const outer = spick(2) === 0;
    let e = outer ? "st" : sone(["Store(w)", "Store(made(3))", "Store(\"f\" + w)"]);
    const route = spick(4);
    if (route === 1) { e = `pass(${e})`; features.add("pass"); }
    else if (route === 2) { e = `ida(${e})`; features.add("function"); }
    else if (route === 3) { e = `Wrap(${e}).inner`; features.add("constructor"); }
    const n = tmp++;
    const kinds = {
      "holder-setter": (S, W) => sone([
        [`val h${n} = Holder(null)`, `h${n}.set(${S})`, `h${n}.inner?.push(${W})`],
        [`val h${n} = Holder(null)`, `h${n}.inner = ${S}`, `h${n}.inner?.push(${W})`],
        [`val b${n} = Box<Sink>(Store("b"))`, `b${n}.set(${S})`, `b${n}.v.push(${W})`]]),
      "map": (S, W) => sone([
        [`val m${n}: Map<string, Sink> = Map()`, `m${n}.set("k", ${S})`, `m${n}.get("k")?.push(${W})`],
        [`val m${n}: Map<string, Sink> = Map()`, `m${n}.set("k", ${S})`, `val got${n} = m${n}.get("k")`, `if (got${n} != null) got${n}.push(${W})`]]),
      "lambda-param": (S, W) => sone([
        [`val f${n} = { x: Sink -> x.push(${W}) }`, `f${n}(${S})`],
        [`val f${n} = { x: Wrap -> x.inner.push(${W}) }`, `f${n}(Wrap(${S}))`],
        [`each([${S}], { x: Sink -> x.push(${W}) })`]]),
      // (ff's second round, on shp-c0: a generic or a setter helper storing into a local holder or array, a lambda kept
      // and called later, and the setter of an extension or an interface.)
      "generic-helper": (S, W) => sone([
        [`val b${n} = Box<Sink>(Store("b"))`, `store(b${n}, ${S})`, `b${n}.v.push(${W})`],
        [`val b${n} = Box<Sink>(Store("b"))`, `setBox(b${n}, ${S})`, `b${n}.v.push(${W})`],
        [`val xs${n}: array<Sink> = []`, `add(xs${n}, ${S})`, `xs${n}[0].push(${W})`]]),
      "setter-helper": (S, W) => sone([
        [`val h${n} = Holder(null)`, `setInto(h${n}, ${S})`, `h${n}.inner?.push(${W})`],
        [`val xs${n}: array<Sink> = []`, `appendTo(xs${n}, ${S})`, `xs${n}[0].push(${W})`]]),
      "stored-lambda": (S, W) => sone([
        [`val f${n} = { x: Sink -> x.push(${W}) }`, `val g${n} = f${n}`, `g${n}(${S})`],
        [`val fs${n} = [{ x: Sink -> x.push(${W}) }]`, `fs${n}[0](${S})`],
        [`FH({ x: Sink -> x.push(${W}) }).f(${S})`],
        [`mkPusher(${W})(${S})`]]),
      "ext-setter": (S, W) => sone([
        [`val h${n} = Holder(null)`, `h${n}.put(${S})`, `h${n}.inner?.push(${W})`],
        [`val h${n}: Setter = HSet(null)`, `h${n}.put(${S})`, `h${n}.fire(${W})`]]),
      "adopt-method": (S, W) => sone([
        [`val h${n} = Adopter(null)`, `h${n}.adopt(${S}, ${W})`],
        [`val h${n} = Hd(null)`, `h${n}.adopt2(${S}, ${W})`],
        [`val h${n} = Ov(null)`, `h${n}.set(${S}, ${W})`],
        [`val h${n} = Holder(null)`, `h${n}.adopt3(${S}, ${W})`],
        [`[Hd(null)][0].adopt2(${S}, ${W})`], [`[Ov(null)][0].set(${S}, ${W})`]]),
      "field-helper": (S, W) => sone([
        [`pushInto(Wrap(${S}), ${W})`], [`pushHeld(Holder(${S}), ${W})`], [`pushInto(Wrap(pass(${S})), ${W})`]]),
    };
    const kind = sone(Object.keys(kinds));
    features.add(`shape:${kind}`);
    if (spick(2) === 0) {
      features.add("via:param");
      const lines = kinds[kind]("s", "w");
      helpers.push(`fun go${n}(s: Sink, w: string): void {\n    ${lines.join("\n    ")}\n    return\n}`);
      return [`go${n}(${e}, w)`, outer];
    }
    features.add("via:inline");
    return [kinds[kind](`toSink(${e})`, "w").join("\n    "), outer];
  };
  let leak = false;
  const shaped = shape();
  if (shaped) { stmts.push(shaped[0]); if (shaped[1]) leak = true; }
  // (FUZZ_ONLY_SHAPES=1: the shape statement alone, so a refusal or a hole is the shape's.)
  const count = process.env.FUZZ_ONLY_SHAPES === "1" ? 0 : 1 + pick(4);
  for (let i = 0; i < count; i++) {
    if (rand() < 0.35) { // a Sink value into a module value or an object that dies, or a push into it
      const [e, outer] = sink(pick(4));
      const r = pick(5);
      if (r === 0) { features.add("sink:map-sink"); stmts.push(`gm.set("s${pick(3)}", toSink(${e}))`); if (!outer) leak = true; }
      else if (r === 1) { features.add("sink:sink-array"); stmts.push(process.env.FUZZ_AVOID === "sink:sink-array" ? `sks.append(toSink(${e}))` : `add(sks, toSink(${e}))`); if (!outer) leak = true; }
      else if (r === 2) { features.add("sink:holder"); stmts.push(`ghold.set(toSink(${e}))`); if (!outer) leak = true; }
      else if (r === 3) { features.add("local-sink"); stmts.push(`val hh${tmp} = Holder(null)\n    hh${tmp++}.set(toSink(${e}))`); }
      else { features.add("sink:push"); stmts.push(`${e}.push(w)`); if (outer) leak = true; }
    } else {
      const [x, region] = str(pick(4));
      const [s, l] = stringSink(x, region);
      stmts.push(s); if (l) leak = true;
    }
  }
  const body = stmts.map((s) => "    " + s).join("\n");
  const common = (blockOpen) => `${PRELUDE}${helpers.join("\n")}
fun run(w: string): void {
${body}
    return
}
fun main {
    gm.set("k", toSink(st))
    val n = ${blockOpen} { run("a" + "b")
        0 }
    val churn = region {
        val ct: array<string> = []
        for (ci in 0 until 300) ct.append(made(ci + 1000))
        ct.size
    }
    val extra: array<array<int>> = []
    for (k in 0 until 200) extra.append([k, k + 1, k + 2, k + 3])
    println("$n $churn \${extra.size} \${st.items} \${gbox.v} \${gbg.v.items} \${(gn.next ?? gn).s} \${gn.s} \${gstrs[gstrs.size - 1]} \${gstrs.size} \${gcbs.size} \${sks.size} \${gm.size}")
    var line = ""
    for (cb in gcbs) { cb("!")
        line = line + "c" }
    println(line)
    for (s in sks) println(s.get())
    for (key in ["k0", "k1", "k2", "s0", "s1", "s2"]) { val found = gm.get(key)
        println(if (found == null) "-" else found.get()) }
    val held = ghold.inner
    println(if (held == null) "-" else held.get())
}
`;
  return { region: common("region"), plain: common("plain"), leak, features: [...features].sort() };
}

const known = process.env.FUZZ_KNOWN ? fs.readFileSync(process.env.FUZZ_KNOWN, "utf8").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#")) : [];
const tally = { programs: 0, built: 0, refused: 0, refusedSafe: 0, invalid: 0, buildFailures: 0, holes: 0, knownHoles: 0, mismatches: 0 };
const refusedLog = path.join(outDir, "refused.tsv");
fs.writeFileSync(refusedLog, "index\tleak\tcode\tfeatures\n");
const findings = [];
// No input. With a pipe as stdin the native link can fail to find clang under Nix.
const run = (cmd, args, env, extra = {}) => spawnSync(cmd, args, { stdio: ["ignore", "pipe", "pipe"], timeout: seconds * 1000, killSignal: "SIGKILL", encoding: "latin1", maxBuffer: 1 << 26, env: { PATH: process.env.PATH, HOME: path.join(outDir, "home"), ABLA_SYSROOT: process.env.ABLA_SYSROOT ?? root, ABLA_DEBUG: "0", ...env }, ...extra });
fs.mkdirSync(path.join(outDir, "home"), { recursive: true });
const first = Number(process.env.FUZZ_FIRST ?? 0);
const paired = process.env.FUZZ_PAIRS === "1";
function* cases() {
  for (let index = first; index < first + count; index++) {
    for (const test of paired ? pairedCases(index) : [build(index)]) yield { index, ...test };
  }
}
programs: for (const { index, region, plain, leak, features, entry } of cases()) {
  tally.programs++;
  const note = (kind, detail) => {
    const n = findings.length; const out = path.join(outDir, `hole-${n}.ab`); fs.writeFileSync(out, region);
    const replay = paired ? `\n  FUZZ_PAIRS=1 FUZZ_FIRST=${index} node tools/region-fuzz/fuzz.mjs build/ablac ${seed} 1 "$(mktemp -d)" ${seconds}` : "";
    const line = `${kind} seed ${seed} index ${index} leak=${leak} features=${features.join(",")}: ${detail}\n  kept ${out}${replay}`;
    findings.push(line); fs.appendFileSync(path.join(outDir, "findings.txt"), line + "\n");
  };

  const sourceRegion = path.join(outDir, "prog-r.ab"), sourcePlain = path.join(outDir, "prog-p.ab");
  fs.writeFileSync(sourceRegion, region); fs.writeFileSync(sourcePlain, plain);
  // The front end alone decides: --emit-llvm is a fraction of a build.
  const compiled = run(compiler, ["--diagnostic-format=legacy", "--emit-llvm", sourceRegion], {}, { stdio: ["ignore", "ignore", "pipe"] });
  if (compiled.status !== 0) {
    const text = (compiled.stderr ?? "") + (compiled.stdout ?? "");
    const code = (features.includes("shape:captured-receiver") &&
      /^error\[E_SEMANTIC\]: (function\.argument:(?:invoke|via))@\d+:noescape:/m.exec(text)) || /^error\[[A-Z_]+\]: (region\.[a-z-]+)/m.exec(text);
    if (paired && (!leak || compiled.status !== 1 || code?.[1] !== "function.argument:" + entry ||
        (text.match(/^error\[/gm) ?? []).length !== 1)) {
      note(leak ? "wrong refusal" : "safe read refused", (text || compiled.error?.message || compiled.signal || "no diagnostic").slice(0, 400));
    }
    if (code) { tally.refused++; if (!leak) tally.refusedSafe++; fs.appendFileSync(refusedLog, `${index}\t${leak}\t${code[1]}\t${features.join(",")}\n`); }
    else { tally.invalid++; fs.appendFileSync(path.join(outDir, "invalid.txt"), `${index}: ${(/error\[[^\n]*/.exec(text) ?? ["(no error line)"])[0].slice(0, 200)}\n`); }
    continue;
  }
  if (features.includes("shape:captured-receiver") && leak) {
    tally.holes++;
    note("captured receiver kept a region argument", "expected a noescape refusal");
    continue;
  }
  for (const [variant, source] of [["region", sourceRegion], ["plain", sourcePlain]]) {
    const build = run(compiler, ["build", source, "-o", path.join(outDir, variant + ".bin"), "--fast", "--no-cache"], {});
    if (build.status !== 0) {
      tally.buildFailures++;
      const reason = build.error?.message ?? build.signal ?? "exit " + build.status;
      note("build failed", `${variant} (${reason}): ${(build.stderr ?? "").trim().slice(-800)}`);
      continue programs;
    }
  }
  tally.built++;
  const expected = run(path.join(outDir, "plain.bin"), [], {});
  if (paired && expected.status !== 0) { note("reference failed", expected.error?.message ?? expected.signal ?? expected.status); continue; }
  const runtimeFailure = (kind, detail) => {
    if (!paired && known.some((k) => features.includes(k))) { tally.knownHoles++; return; }
    tally.holes++;
    note(kind, detail);
  };
  for (const env of [{}, { ABLA_GC_STRESS: "1" }]) {
    const label = env.ABLA_GC_STRESS ? "with ABLA_GC_STRESS" : "plain run";
    const got = run(path.join(outDir, "region.bin"), [], env);
    if (got.signal || got.error) { runtimeFailure("crash", `${label}: ${got.signal ?? got.error?.code}`); break; }
    if (got.status !== expected.status || got.stdout !== expected.stdout) {
      tally.mismatches++;
      runtimeFailure("garbage", `${label}: exit ${got.status} vs ${expected.status}; output differs: ${JSON.stringify((got.stdout ?? "").slice(0, 160))} vs ${JSON.stringify((expected.stdout ?? "").slice(0, 160))}`);
      break;
    }
  }
}
fs.writeFileSync(path.join(outDir, "summary.json"), JSON.stringify(tally) + "\n");
console.log(JSON.stringify(tally)); for (const f of findings) console.log(f);
process.exit(findings.length ? 1 : 0);
