# Abla ergonomics: where real code is awkward

What writers fight in Abla code today, ranked by how often it occurs and what each occurrence costs. This is a survey, not a set of
proposals: each item says what the code does and what that costs, with counts and real examples. Changes to the language
(syntax, semantics, types, defaults, API shape) are André's decisions.

## What earlier surveys covered

Four earlier surveys counted repeated syntax shapes, and most of them already have a decision. This survey does not count them
again: JSON object construction (`$json`), `?? return` null guards, `if (!x.succeeded) return` result guards (typed results,
#124/#131, follow-up D1), field copies (`x.copy(f = v)`, #125/#132), named-argument shorthand (#126), `+=` updates, index-and-value
loops, transformed arrays (`mapped`, #137), `&&=`/`||=` (#147), import sets (#148) and long log strings. The earlier reports are
in the shared notes: `abla/ablac-language-ergonomics-1216.md`, `abla/ablac-sibling-ergonomics-1266.md`,
`abla/ablac-ergonomics-decisions-1266.md` and `abla/ablac-ergonomics-decisions-next.md`.

This survey looks for four other kinds of pain:

- boilerplate that repeats;
- workarounds, often explained by a comment;
- fights with ownership and regions;
- error messages that send writers the wrong way.

## Method

The corpus is the committed default branch of five repositories, frozen on 2026-11-29:

| Repository | Revision | `.ab` files | Lines |
|---|---|---:|---:|
| novakind | `61f5b045c9af` | 1,397 | 184,993 |
| abla-one | `e593726bb572` | 175 | 22,751 |
| abla-grad | `efc9887d5511` | 157 | 23,295 |
| abla-lsp (Abla parts) | `5351567696443` | 4 | 43 |
| ablac `src/` and `stdlib/` | `93f6ed0ca937` | 367 | 286,153 |

`*.expected.ab` files and `vendor/` are left out. Tests and tools are counted.

- **"Siblings"** below means novakind, abla-one and abla-grad, the code written by users of the language. The compiler and the
  standard library are counted separately, because their writers know the rules best.
- **Counts** are lines matched by a regular expression. They are screening counts unless the text says how many matches were
  checked by hand.
- **Diagnostics** were probed with the installed v0.2.79 compiler and checked against master. Evidence that a message was
  actually hit comes from commit history and the shared agent notes.

The rank is count × cost. Cost uses the earlier surveys' scale:

| Cost | What it means |
|---:|---|
| 1 | a repeated spelling |
| 2 | a repeated guard, or bookkeeping a reader has to decode |
| 3 | a contract the writer must keep by hand, which fails silently when missed |
| 4 | a step around a safety rule, or a message that sends the writer the wrong way |

The weights are editorial, not measured time.

## The top ten

| # | Pattern | Kind | Siblings | Compiler + stdlib | Cost | Score |
|---:|---|---|---:|---:|---:|---:|
| 1 | Empty collections restate their element type | language | 3,427 | 2,858 | 1 | 6,285 |
| 2 | Bytes written as numbers (no character literals) | language | 727 | 2,043 | 2 | 5,540 |
| 3 | `void` functions end in a bare `return` | language | 1,831 | 1,507 | 1 | 3,338 |
| 4 | Arrays and records copied by hand to own them | language / stdlib | 237 | 218 | 3 | 1,365 |
| 5 | Explicit int and float conversion calls in arithmetic | language | 434 | 238 | 2 | 1,344 |
| 6 | Errors carried in a global string or a `-1` | stdlib | 101 | n/a | 3 | 303 |
| 7 | Raw descriptors rewrapped and disarmed with `-1` | language (ownership) | 41 | 10 | 4 | 204 |
| 8 | Standard library helpers written again because they are private or missing | stdlib | 22 | n/a | 3 | 66 |
| 9 | Diagnostics that point the wrong way | diagnostics | 13 recorded hits | n/a | 4 | 52 |
| 10 | Statements reordered, or references replaced by indexes, to end a borrow | language (ownership) | 8 commits | n/a | 4 | 32 |

Items 9 and 10 count only what history and notes recorded, so they are lower bounds. A message that misleads is fixed and
forgotten, and leaves no line in the code to count.

### 1. Empty collections restate their element type

Score 6,285 (cost 1).

**Count:**

- `val x: array<T> = []` occurs 3,207 times in the siblings and 2,603 in the compiler and stdlib.
- `: Map<K, V> = Map()` occurs 220 and 255 times.
- 8 were checked by hand, all of them locals or globals that are filled later.

An empty literal needs an expected type (`docs/language.md:555`), and a later `append` does not supply one.

```abla fragment
val inklingIdLog: array<int> = []                                    // abla-grad/src/model/inkling.ab:18
val communications: array<NovaKindMonthlyCommunication> = []         // novakind/server/client_api_support.ab:231
val offsets: Map<string, int> = Map()                                // abla-grad/src/model/inkling.ab:37
```

**Cost:** one type written out per declaration. Each one is cheap, but this is the most common declaration shape in the corpus, and
long record type names make it a whole line.

### 2. Bytes written as numbers, and ASCII helpers written again in each file

Score 5,540 (cost 2).

**Count:** a byte compared against a printable or whitespace code occurs 727 times in the siblings (novakind 502, abla-one 166,
abla-grad 59) and 2,043 times in the compiler and stdlib. 12 were checked by hand, all real. Two related habits:

- Decimal parsing by hand (`* 10 + … - 48`) occurs 86 times in the siblings. `string.parseInt()` exists but has no callers in
  novakind or abla-one; about half of the hand parsers could use it, and the rest need decimals or limits.
- Private character-class helpers (`…Digit(c: int)`, `…Hex`, `…Space`) are defined 24 times in the siblings and 41 in the compiler
  and stdlib. abla-one has three near-identical hex decoders.

There are no character literals (`docs/language.md:145`).

```abla fragment
while (end > begin && (value[end - 1] == 32 || value[end - 1] == 9 || value[end - 1] == 10 || value[end - 1] == 13))   // novakind/server/auth.ab:234
val year = (period[0] - 48) * 1000 + (period[1] - 48) * 100 + (period[2] - 48) * 10 + (period[3] - 48)                // novakind/domain/invoicing.ab:120
if (b >= 48 && b <= 57) b - 48 else if (b >= 97 && b <= 102) b - 87 …                                                 // abla-one/src/raster/raster.ab:215
```

**Cost:**

- The writer looks up ASCII codes, and the reader can't see that `58` is `:`.
- Range mistakes are easy to write and hard to review.
- The same classifier is rewritten, and tested again, in each file.

### 3. `void` functions end in a bare `return`

Score 3,338 (cost 1).

**Count:** a function or method whose last line is `return` occurs 1,831 times in the siblings (novakind 1,524) and 1,507 in the
compiler and stdlib.

A `void` body whose last expression has a value is an error (`function.result:f:void:…`), and the documented remedy is to end the
body with `return` (`docs/language.md:856`).

14 call-ended cases were checked by hand:

- In 5, the callee returns a value, so the `return` is required (`ok`, `expectEqual`, `jsonString`, `novakindQuery` twice).
- In 4, the callee is `void`, and the `return` is habit.
- 5 could not be told without the callee.

```abla fragment
    novakindQuery("DELETE …", [...])                                 // novakind/server/email_intake.ab:218
    return
    connection.write(response.render())                              // abla-grad/src/serve/server.ab:66
    return
```

**Cost:** an extra line on most `void` functions, and a compile error the first time a writer forgets it. After that, the habit
spreads to functions that don't need it.

### 4. Arrays and records copied by hand to own them

Score 1,365 (cost 3).

A `val` alias of an object with mutable state can't be stored or returned (`docs/ownership.md`). Code that wants to keep or return
a field's array or record rebuilds it first. Arrays have no append-all or concatenation, so the rebuild is a loop.

**Count:**

- Append-all loops (`for (x in a) b.append(x)`): 200 in the siblings and 197 in the compiler and stdlib. 10 were checked by hand,
  all real.
- Same-type `…Copy`, `…Snapshot`, `…Clone` and `…Owned` functions: 58 found by name (novakind 34, compiler 20, abla-one 3,
  stdlib 1).
  - All 58 were checked: about 47 are whole copies, and the other 11 only share the name.
  - A comment or commit confirms the ownership motive for 20 of them.

```abla fragment
// Own copies of remote/captured facts for volatile POS state and commands.            novakind/domain/pos_copy.ab:3 (17 copy functions follow)
fun oneCopyEntries(entries: array<StyleEntry>) … for (entry in entries) out.append(entry)     // abla-one/src/core/style.ab:99, called by every Style builder
// The result is a new array of its own (callers may return it), not a view of the one sorted   ablac/stdlib/abla/text/entry.ab:453
```

**Cost:**

- Each copy is a field list that someone has to maintain.
- A field added to the record and missed in the copy is dropped with no error.
- `novakindPosSnapshot` (`novakind/one/pos_state.ab:61`) copies about 58 fields one by one. It came from commit `f2f1e479b`
  ("own facts across rendering callbacks"). The agents' note "Rebuild copies every field" records the same silent loss in the
  compiler.

### 5. Explicit int and float conversion calls in arithmetic

Score 1,344 (cost 2).

**Count:**

- `f32ToF64`, `f64ToF32`, `f64FromInt`, `f32FromInt`, `f32ToInt` and `f64ToInt` are called 434 times in the siblings (abla-grad 312,
  abla-one 100) and 238 times in the compiler and stdlib.
- 92 sibling lines hold two or more of them.
- 8 were checked by hand, all real.

```abla fragment
k.t.setPadding(n, f64FromInt(onePad(r, "Left")), f64FromInt(onePad(r, "Top")), f64FromInt(…), f64FromInt(…))       // abla-one/src/layout/layout.ab:492
oneFillRect(surface, f64ToInt(minX), f64ToInt(minY), f64ToInt(maxX) - f64ToInt(minX), …)                           // abla-one/src/raster/raster.ab:334
val m = if (f32ToF64(v) < 0.0) -f32ToF64(v) else f32ToF64(v)                                                        // abla-grad/src/cli/logits_prefill.ab:226
```

**Cost:** formulas become hard to read and check. Widening conversions that lose nothing (`f32` to `f64`, `int` to `f64`) are
written the same way as the lossy ones, so the lossy ones don't stand out.

### 6. Errors carried in a global string or a `-1`

Score 303 (cost 3).

**Count:**

- In abla-grad, 12 modules define `fun …LastError(): string` over a private global, and these are read 258 times.
- 101 sites set the global and then return `null`, `false` or `-1`.
- In the siblings, `return -1` occurs 220 times, against 8 functions returning `int?`.
- All 12 definitions were read.

```abla fragment
private var inklingError = ""                                        // abla-grad/src/model/inkling.ab:16
inklingError = weightsLastError()                                    // abla-grad/src/model/inkling.ab:160
return null
… ?? return generateError(inklingConfigLastError())                 // abla-grad/src/cli/generate.ab:156
```

**Cost:**

- The error is global mutable state, so a stale message from an earlier call can be reported.
- Each layer has to copy it upward by hand.
- This code base, newer than NovaKind, avoids `ok` records entirely, so it adds to follow-up D1 (typed results): the shipped
  sealed-result APIs have no callers outside ablac.

### 7. Raw descriptors rewrapped and disarmed with `-1`

Score 204 (cost 4).

**Count:**

- A handle's `descriptor`, `handle`, `fd` or `pid` is set to `-1` outside its own class 51 times: novakind 30, stdlib 10,
  abla-grad 7, abla-one 4. About 25 were checked by hand, all real.
- Temporary handles are built around a raw number 72 times.
- The stdlib has 17 private `trusted fun …View(descriptor: int)` helpers.

Records, closures and queues hold an `int` descriptor because they can't hold the resource, so each use wraps the number in a
handle, uses it, and disarms it.

```abla fragment
// Writes `text` to the socket `descriptor` without taking ownership (closures cannot capture the connection itself).
var link = TcpConnection(descriptor)                                 // abla-grad/src/serve/server.ab:58
val written = link.write(text)
link.descriptor = -1
```

abla-one's `src/backends/web_live.ab:23` has three `trusted` helpers of the same shape. `ablac/stdlib/abla/sys/linux/net/entry.ab`
disarms a destructor "so the Unix resource keeps sole ownership".

**Cost:**

- The affine guarantee is switched off by hand.
- A forgotten `= -1` closes a live descriptor twice.
- Since #1310 these helpers need `trusted`, so application code gains `trusted` functions for routine I/O.

### 8. Standard library helpers written again because they are private or missing

Score 66 (cost 3).

**Count:**

- 9 novakind files contain the days-from-civil date algorithm (`146097`). The stdlib's `dateDaysFromCivil` is `private`
  (`stdlib/abla/date/entry.ab:25`).
  - The public API already covers most of it: `utcMilliseconds(year, month, day) / 86400000` is the day number, and
    `utcIso8601Parse` reads a date-only `"2026-10-06"`.
  - `domain/finance.ab:68` also rewrites `dateDaysInMonth`, which is public. So part of the cost is finding what exists.
- `novakind/domain/pt_region.ab:20` notes that "stdlib lowercase is ASCII-only" and chains 12 `.replace("Á","á")` calls.
- `tail(text, size)` is defined in 4 novakind test files and `toInt` in 8.

**Cost:** hand copies of an algorithm drift apart, and each copy needs its own tests.

### 9. Diagnostics that point the wrong way

Score 52 (cost 4).

These messages were checked against the installed v0.2.79 compiler and are still the same on master.

- **A function that exists elsewhere is reported as unknown.**
  - The message is `error[E_SEMANTIC]: call.target:orgMine`, with no hint, when the function exists in a module the file doesn't
    import.
  - When two names are equally close it also gives no hint: `printl` with both `print` and `println` in scope.
  - NovaKind `807557ff4` hit this (a helper in a phone-only module), and `71fa150fa` (a dependency the import pulled in).
  - The release notes record `call.target:stripeOAuthClient` as one that "looked like a compiler regression" while the cause was
    a sibling checkout with uncommitted edits.
  - About 10 recorded hits in all.
- **Calling a nullable function value is reported as a missing function or method.**
  - `val g: (() -> int)?` then `g()` gives `call.target:g`.
  - A field `f: (() -> int)?` then `b.f()` gives `method.unknown:Box.f`, though the field exists.
  - Neither mentions that the value is nullable.
  - abla-xml was designed around interfaces after hitting this (`abla/abla-xml.md` in the shared notes).
- **The first help line contradicts the error for a closure that changes what it captured.**
  - It reads "`twice` takes `function` there, and this argument is `()->i64`", before the correct line about `FnMut`. The cause
    is that the help splits the reason code on `:`, which cuts the function types apart.
  - NovaKind `405712e2c` read the error as a refusal and moved its state to globals. `546e157cf` undid that the same day, after
    someone read `docs/ownership.md`.
- **A missing `return` on one path blames a `void` value.**
  - `fun f(n: int): int { if (n > 0) return 1 }` gives `function.result:f:i64:void` with "this value is `void`". Nothing says
    that a path has no return.
  - Found by probe; no recorded hit.

The 2026-11 diagnostics audit (`diagnostics-audit/report.md` in the shared notes) gives the wider picture:

- 225 of 243 `E_`/`W_` codes have no help line.
- Of about 210 semantic reason codes, about 70 can get one.
- Common mistakes still print only the code: `if.condition`, `assignment.immutable:x`, `method.unknown:string.lenght`, and
  `member:P.z` when two fields tie.

**Cost:** each of these sends the writer to the wrong place: a missing import, a refused closure, a compiler regression. The
evidence shows changed designs and same-day reverts.

### 10. Statements reordered, or references replaced by indexes, to end a borrow

Score 32 (cost 4).

**Count:**

- 7 NovaKind commits are verified as fixing code around a borrow, plus the `FnMut` revert above.
- A commit regex for borrow, `FnMut`, affine, `E_BORROW` and use-after-move finds 12 in novakind and 3 in abla-one. The other 5
  novakind matches and all 3 abla-one matches were not about the language.

```text
3f054d124  hook reads JSON by index, no borrowed nullables: `fun hookField(j): borrow(j) Json?` became an index lookup returning -1,
           and every caller re-indexes from the root (request.values[e].values[t]); +29 −22 lines
7b7e0261a  Keep mutable POS helper borrows explicit outside the short-circuit guard: one `a || b` became three statements, and
           three read-only helpers became `var state`
```

`novakind/one/chat_extra_adapter_ui.ab:30` keeps the lesson as a comment: "billText takes the app mutably, so read the typed
fields before `work` borrows it". The stdlib has the same habit (`json/entry.ab:5287`): "no mutable borrow is saved as a val".

A related screening count, not verified: NovaKind declares `(var app: NovaKind` 1,724 times against 176 `(app: NovaKind`.
`7b7e0261a` shows `var` spreading onto read-only helpers, but the motive of the rest was not checked.

**Cost:** whether code compiles depends on statement order. Each fix is found only after another compile round, and the
workaround (indexes, `var`, extra globals) is weaker than the code it replaces.

## Checked and set aside

- **Regions are barely used, so they are not fought.** There are 4 `region {` blocks, all in the stdlib, and none in the
  siblings.
- **Explicit `.close()` calls (722)** mostly close resources that would close themselves at the end of scope. This is habit, not
  pain.
- **Swapping service state through locals** occurs only in the compiler. In `src/analysis_graph.ab:775`, `graphSwapSide` takes 60
  lines to swap 13 fields. The 17 truncate-and-refill swaps are 15 in `src/` and 2 in novakind.
- **Workaround comments are rare.** About 13 name the language; most "can't" and "must" comments are about the business domain.
- **Smaller or domain-specific findings:**
  - Size-limit arguments (about 50) and zero-padding (17 inline) are too small to rank.
  - Kind strings compared in `when` (604) are mostly wire-protocol values.
  - abla-grad's GPU launches pass a buffer and an offset as two parameters (127 pairs), which is domain-specific.
- **Two playground diagnostics, low cost and no recorded hits:**
  - A lambda as an `if` branch gets parser advice about a missing operand.
  - Every failure ends with "LLVM compilation failed", even for a semantic error, which misleads beginners in the playground.

## Reproduce

The frozen sources, revisions and scan outputs are in `~/archive/ablac-ergonomics-pain.20261129/` on the build host:

- `src/` holds the five trees;
- `revisions.tsv` holds the full revisions;
- `scans/` holds `count.sh`, the hit lists for copies, rewraps and disarms, and the probe programs.

The diagnostic probes were run with `ablac` v0.2.79 (installed) and compared with master `93f6ed0ca`.
