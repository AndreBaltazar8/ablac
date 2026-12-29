# Compile-time subparsers

Status: working staged implementation. Abla-defined handlers, transactional
registration, opaque token/raw-source cursors, bounded parser stacking, and
syntax builders are implemented. The JSON and HTML providers are both written
in Abla and contain no privileged provider logic in stage 0.

## Invocation and phases

An embedded expression begins with `$` and a registered parser name:

```abla
import "abla/io"
import "abla/json"
import "abla/html"

fun main {
    val count = 1
    val document = $json {"testKey": "value"}
    val view = $html <div>{count + 20}</div>
    val frozen = #$json {"answer": 42}
    val encoded = #$jsons {"answer": 42}
    println("${document.get("testKey").asString()} ${frozen.getInt("answer")} $encoded ${view.tag}")
}
// output:
// value 42 {"answer":42} div
```

The named subparser always runs during compilation because it extends the
source grammar. It returns an ordinary typed Abla expression. That returned
expression is phase-neutral: it executes at runtime in the first two examples
and in the shared compile VM under `#` in the third. A handler must not smuggle
compile-only host values into runtime IR.

The `$json` provider uses the same [JSON model](json.md) as `jsonParse`. It
accepts integer, fractional, and exponent number forms without converting them
through floating point, including across formatted multi-line literals. Other
keys and values are handed back to the base parser as Abla expressions. The
companion `$jsons` provider delegates to that grammar and wraps the resulting
tree in deterministic `jsonStringify`; `#$jsons` therefore leaves a validated
static string in the runtime program.

`$jsonw(buffer) value` appends directly to a `ByteBuffer`, returning that buffer.
It uses the same parser and value types as `$json`, but lowers the schema to
appends instead of constructing a runtime tree. Static punctuation and literals
are combined during compilation; interpolated strings use the usual JSON
escaping and number literals retain their exact spelling. See [JSON](json.md)
for streaming examples and evaluation order.

All three JSON forms accept guarded object members, `if (condition) "key": value`.
A false guard skips that member's key and value; the writer emits the necessary
commas directly, including for objects whose members are all optional.

### HTML attributes and serialization

`$html` accepts a single element with paired tags and nested children.
Use quoted literal values for static attributes, `name={value}` for Abla string
expressions, and a bare name for a boolean attribute. To add an ordered group
of conditional or computed attributes, put an `array<HtmlAttribute>` expression
in braces between the attributes. Construct these values with
`ablaHtmlAttribute(name, value)` and `ablaHtmlBooleanAttribute(name)`.

```abla
import "abla/html"
import "abla/io"

fun main {
    val url = "/search?q=a&b"
    val attributes = [ablaHtmlAttribute("title", "Open the search page")]
    val anchor = $html <a href={url} {attributes}>Search</a>
    println(anchor.render())
}
// output:
// <a href="/search?q=a&amp;b" title="Open the search page">Search</a>
```

`Html.render()` emits the tree as HTML. It escapes ordinary text and dynamic
attribute values. Literal text and quoted attributes retain authored character
references. A child expression of type `Html` inserts its subtree.

For a list of children, pass the `array<Html>` to `ablaHtmlElement` and
insert the parent as one child. The rows stay in the tree and each cell's
text is escaped when you render the table.

```abla run
import "abla/html"
import "abla/test"

fun table(rows: array<Html>): Html {
    val body = ablaHtmlElement("tbody", rows)
    $html <table>{body}</table>
}

fun main: int {
    val rows: array<Html> = []
    expectEqual(table(rows).render(), "<table><tbody></tbody></table>")
    for (name in ["A&B", "<b>"]) rows.append($html <tr><td>{name}</td></tr>)
    val page = table(rows)
    expectEqual(page.render(), "<table><tbody><tr><td>A&amp;B</td></tr><tr><td>&lt;b&gt;</td></tr></tbody></table>")
    expectEqual(page.querySelector("td").render(), "<td>A&amp;B</td>")
    testsPassed()
}
// output:
// 3 checks, 0 failed
```

Use `ablaHtmlRaw(markup)` only for trusted, already-rendered markup.
Void elements such as `img` and `meta` have no closing tag. SVG and MathML elements
can use the self-closing syntax inside their corresponding roots.

Use trusted template structure for tag and computed attribute names. The
serializer escapes HTML syntax. Supply trusted script and style bodies as
explicit raw markup: a text child of `script` or `style` is left out when
rendered, inside SVG and MathML too (an SVG `script` runs as well), as is one
of the other raw-text elements such as `iframe` or `noscript` outside them.

### URLs and event handlers

A value from Abla in a URL attribute (`href`, `src`, `action`, `formaction`,
`poster`, `cite`, `xlink:href` and the like, through a hole or
`ablaHtmlAttribute`) is checked when rendered: one whose scheme is
`javascript:`, `vbscript:` or `data:` is written as
`about:invalid#abla-unsafe-url`. The scheme is read as a browser reads it, in
any case, with whitespace and control characters anywhere dropped and
character references decoded, so `JaVaScRiPt:`, `java\tscript:` and
`&#106;avascript:` are refused too. Other URLs, relative ones included, are
written as given (escaped).

```abla
import "abla/html"
import "abla/io"

fun main {
    val link = "JaVaScRiPt:alert(1)"
    println(($html <a href={link}>Open</a>).render())
    println(($html <a href={"/search?q=1"}>Search</a>).render())
}
// output:
// <a href="about:invalid#abla-unsafe-url">Open</a>
// <a href="/search?q=1">Search</a>
```

The same check applies to each `;`-separated item of `values`, `to`, `from` and
`by` on an SVG `animate`, `set`, `animateMotion` or `animateTransform`, since
these set the animated attribute, which can be an `href`.

An event handler (`on...`) runs its value as script, and an iframe's `srcdoc`
is a whole document whose scripts run (escaping does not change that), so a
hole that fills one is a compile error, and an `ablaHtmlAttribute` with either
name is left out when rendered.

```abla error
import "abla/html"

fun invalid(code: string): Html = $html <button onclick={code}>Go</button>
// error: an Abla expression cannot fill the event handler attribute onclick
```

```abla error
import "abla/html"

fun invalid(page: string): Html = $html <iframe srcdoc={page}></iframe>
// error: an Abla expression cannot fill the attribute srcdoc
```

Attribute values authored in the `$html` source are not checked. For a value
the program wrote or fully checked, such as a `data:` image or a handler of its own,
`ablaHtmlTrustedAttribute(name, value)` in an attribute group skips both
checks; its value is still escaped. It is an ordinary function, not a
`trusted` one. It, `ablaHtmlRaw` and authored source are the only ways past
the checks, so an audit searches for those two names. An `HtmlAttribute` or
`Html` built with its constructor is checked like any value from Abla (an
attribute with a source quote too): a raw node from anywhere but `ablaHtmlRaw`
is written as escaped text (and left out inside `script` or `style`), and the
exemption that lets an attribute or node past covers only the exact name and
value it was made for.

```abla
import "abla/html"
import "abla/io"

fun main {
    val own = [ablaHtmlTrustedAttribute("src", "data:image/gif;base64,R0lGODlhAQABAAAAACw="), ablaHtmlTrustedAttribute("onload", "ready()")]
    println(($html <img {own}>).render())
}
// output:
// <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" onload="ready()">
```

The exemption's type is private to `abla/html`, so a program cannot make one:

```abla error
import "abla/html"

fun forged(code: string): HtmlAttribute = HtmlAttribute("onclick", code, "", HtmlExemption("onclick", code))
// error: name.private:HtmlExemption
```

An unquoted literal attribute value is a compile error.

```abla error
import "abla/html"

fun invalid(): Html = $html <img src=logo.svg>
// error: expected a quoted HTML attribute or an Abla expression in braces
```

## Writing a subparser

A subparser is a `compile fun` that takes a `ParserCursor` and returns a
`SyntaxExpression`, the expression that replaces `$name ...` in the
program. Register it with a top-level `#compilerRegisterSubparser("name",
handler)`. From then on, the module (and every module that imports it) can
write `$name`:

```abla
import "abla/io"
import "abla/text"
import "abla/compiler/parser"

// $twice(expression): hand the inside back to the Abla parser, double it.
compile fun parseTwice(cursor: ParserCursor): SyntaxExpression {
    parserExpect(cursor, "(")
    val inner = parserParseAblaExpression(cursor)
    parserExpect(cursor, ")")
    syntaxBinary("*", inner, syntaxInteger(2))
}

// $shout[any text]: read raw source text, upper-case it at compile time.
compile fun parseShout(cursor: ParserCursor): SyntaxExpression {
    parserRawExpect(cursor, "[")
    val text = parserRawTakeUntil(cursor, "]")
    parserRawExpect(cursor, "]")
    syntaxString(text.uppercase() + "!")
}

// $squares 4: build the array literal [1, 4, 9, 16].
compile fun parseSquares(cursor: ParserCursor): SyntaxExpression {
    parserRawSkipWhitespace(cursor)
    val digits = parserRawTakeUntil(cursor, " \n)],;")
    var count = 0
    for (d in digits) {
        if (d < 48 || d > 57) parserFail(cursor, "expected a number after \$squares")
        count = count * 10 + d - 48
    }
    val items: array<SyntaxExpression> = []
    for (i in 1..count) items.append(syntaxInteger(i * i))
    syntaxArray(items)
}

#compilerRegisterSubparser("twice", parseTwice)
#compilerRegisterSubparser("shout", parseShout)
#compilerRegisterSubparser("squares", parseSquares)

fun main {
    val n = 20
    println("${$twice(n + 1)}")
    println($shout[hello, world])
    val table = $squares 4
    println("${table.size} ${table[3]}")
}
// output:
// 42
// HELLO, WORLD!
// 4 16
```

The cursor starts right after the name. A handler reads the source in one
of two ways:

- **Tokens**, as the Abla lexer sees them: `parserAt`, `parserConsume`,
  `parserExpect`, `parserCurrentText`, and `parserTextAhead(cursor, n)` to
  look ahead without consuming. `parserParseAblaExpression` parses one whole
  Abla expression, which may itself contain other `$name` subparsers.
- **Raw bytes**, for text that isn't Abla: `parserRawAt`, `parserRawConsume`,
  `parserRawExpect`, `parserRawTakeUntil(cursor, delimiterBytes)`,
  `parserRawTakeUntilText(cursor, delimiter)`, `parserRawTakeName`,
  `parserRawTakeSymbol`, `parserRawSkipWhitespace`, `parserRawEnd`, and
  `parserRawPosition` for spans.
- **The site**, for what a subparser names after where it is (a generated
  type, a namespace): `parserSiteKey(cursor)`, the method, function or global
  that holds the `$name` and its offset there, as identifier characters
  (`update_112`). A line or an import added above that declaration leaves the
  key alone; a position would move, and rename what it named, which changes
  the program's symbols. Positions are for spans and diagnostics.

For a brace form with its own quoting or comments, register a boundary scanner
as the third argument to `#compilerRegisterSubparser("name", handler, boundary)`.
Import the provider or register it in the same module before writing `$name {...}`.
The scanner starts at the matching form's opening brace and stops just after
its closing brace. Use the raw cursor operations for the body and call
`parserParseAblaExpression` immediately after consuming a `${` opener to expose
a host expression. In the scanner that operation advances to the closing
brace of the hole and produces a placeholder expression. The handler receives
the parsed expression during staging.

The compiler runs the boundary scanner during import discovery with compile
effects disabled. Keep the scanner and its helpers in compile-time functions
from the provider and its earlier imports. Report grammar validation errors
from the handler and share the delimiter scanning logic where possible. A
regular parenthesized form can use the same registration. The boundary scanner
runs for the brace form.

After discovery, the handler sees the original body bytes in a cursor bounded
by the scanner. Abla names and nested providers are recognized in delegated
holes. The rest of the body belongs to the provider. In editor analysis only
standard-library boundary scanners and handlers can run.

It builds its result with the `syntax*` builders: `syntaxInteger`,
`syntaxString`, `syntaxBoolean`, `syntaxNull`, `syntaxIdentifier`,
`syntaxBinary`, `syntaxArray`, `syntaxCall`, `syntaxMember`, `syntaxIndex`,
`syntaxIf`, `syntaxBlock`, `syntaxLocal`, `syntaxVariable`, `syntaxAssign`,
`syntaxReturn`, `syntaxLambda` and `syntaxInferredLambda`. A syntax handle
is consumed when it is put into another node. A name given to
`syntaxIdentifier`, `syntaxCall` or `syntaxAssign` means what it means in
the module that invokes the subparser, its `private` declarations included,
not in the module that declares the handler.

`syntaxCompile(expression, origin = expression)` builds the same expression as `#expression`.
The ordinary compile evaluator evaluates its child and freezes the result into
the program, with the same limits, granted effects and restrictions on values
escaping compile time as a written `#` site. Pass a parsed `origin` when the child
was synthesized without source spans, for example
`syntaxCompile(syntaxCall("buildTable", []), parsedArgument)`. It locates
diagnostics and keeps each frozen site's identity distinct; a child with zero
source spans and no origin is rejected with `E_SYNTAX_COMPILE_ORIGIN`.
The compile-only table builder runs once and its result is embedded in the
program. Unlike returning `syntaxCall` alone, this requires no `#` at the
invocation site. See the independent
`tests/cases/syntax-compile/main.ab` example and the stdlib `$regex` handler.

A call can name its arguments: `syntaxNamedArgument(name, value)` builds what
`name = value` parses to in a call's argument list, and is valid only as an
element of the argument array of `syntaxCall`, `syntaxCallTarget` or
`syntaxMethodCallTarget`. The call then follows the ordinary rules of named
arguments: the names may come in any order, defaults fill the parameters left
out, positional arguments may precede the named ones, and a mistake is the
same `E_NAMED_ARGUMENT_*` error as in source (an unknown name, a positional
argument after a named one, too many arguments, a duplicate, a missing
required parameter, a call with no function to match) reported at the
subparser's `$name` site. A name that is not an identifier fails the
subparser. A named argument anywhere else (as an element of `syntaxArray`, an
operand, a result of its own, or the value of another named argument) fails
the subparser with `E_SUBPARSER_NAMED_ARGUMENT`.

In a finalizer's generated function the same calls work. The handler's result is
what the check above covers; a misplaced named argument in generated code is an
ordinary error of the generated code, located at its origin.

The typed-target forms take them too: in the argument array of
`syntaxCallTarget(target, arguments)` and
`syntaxMethodCallTarget(target, receiver, arguments)`, a
`syntaxNamedArgument` names a parameter of the declaration the handle selects
(a method's parameters exclude its receiver), with the same rules and the
same `E_NAMED_ARGUMENT_*` errors, reported at the generated code's origin.

```abla
import "abla/io"
import "abla/compiler/parser"

fun makeBox(width: int, height: int, depth: int = 1): int = width * 100 + height * 10 + depth

// `$box()` is `makeBox(height = 4, width = 3)`.
compile fun parseBox(cursor: ParserCursor): SyntaxExpression {
    parserExpect(cursor, "(")
    parserExpect(cursor, ")")
    val arguments: array<SyntaxExpression> = [
        syntaxNamedArgument("height", syntaxInteger(4)),
        syntaxNamedArgument("width", syntaxInteger(3))
    ]
    syntaxCall("makeBox", arguments)
}

#compilerRegisterSubparser("box", parseBox)

fun main {
    println("${$box()}")
}
// output:
// 341
```

`parserFail(cursor, message)` reports an error at the cursor. The build
stops with that message:

```abla error
import "abla/compiler/parser"

compile fun parseOne(cursor: ParserCursor): SyntaxExpression {
    parserRawSkipWhitespace(cursor)
    if (parserRawTakeName(cursor) != "one") parserFail(cursor, "expected the word one")
    syntaxInteger(1)
}

#compilerRegisterSubparser("one", parseOne)

fun main: int = $one two
// error: E_SUBPARSER_FAILURE
// error: expected the word one
```

The returned expression is ordinary, phase-neutral Abla. `$twice(n + 1)`
runs at run time, and `#$twice(20)` would run at compile time. The handler
itself always runs at compile time, with compile-time rules: it may use
`compile val` state, and it needs [capabilities](compile-time.md#capabilities-files-environment-processes-network)
to read files or the environment.

## Registration staging

Parser providers are ordinary modules. Registration is an explicit top-level
compile expression in the module prelude:

```abla fragment
#compilerRegisterSubparser("json", parseJson)
```

Stage 0 proceeds in dependency order:

1. parse the base-language prefix up to the first unknown `$name`;
2. discover and load imports visible in that prefix;
3. resolve, type, lower, verify, and execute its compile expressions;
4. validate all pending registrations and publish them as one staging unit;
5. restart parsing, repeating until the complete module is available.

Imports may provide parsers to consumers. A module may use its own parser only
after its registration expression. Registration cycles are diagnostics.
Duplicate or invalid registrations reject the staging unit without publishing
its handlers. Staging is limited to 32 rounds, and parser nesting to 64 frames.

## Cursor contract

The Abla API receives one opaque cursor positioned immediately after the parser
name. A handler may:

- inspect and consume named base-language tokens or exact raw source text;
- read the current token text, or an upcoming token's text without
  consuming it (`parserTextAhead`);
- skip raw whitespace, read raw names, and consume text up to delimiters;
- construct owned syntax with integer, string, Boolean, null, identifier,
  binary, array, member/index, call, conditional, local, return, and block
  builders;
- suspend itself and ask the base parser to parse one Abla expression;
- invoke another registered subparser through that base-parser hand-off;
- return one expression at the cursor position handed back to its caller.

The compiler owns source text and AST nodes. Handlers receive stable handles,
not C++ pointers. Syntax handles are consumed when inserted into another node
and cannot escape into runtime IR.

Read-only `syntaxKind`, `syntaxText`, `syntaxChildCount`, `syntaxChild`,
`syntaxBegin`, and `syntaxEnd` operations expose structure and precise source
spans without exposing mutable compiler objects. A handler may record the
handle as an extension request with an Abla finalizer. That finalizer inspects
function signatures and eligibility through `abla/compiler`, returns either a
bounded compatibility virtual module or an owned generated-AST builder, and the
compiler validates the complete candidate atomically.

Typed inspection covers direct and member calls, receiver and ordered argument
types, enclosing parameters/preceding locals, canonical method identities,
parameter names, and class fields. Compiler-owned resolved-call builders accept
those handles and preserve the selected target as provenance instead of asking
an extension to synthesize a source name. Receiver-less construction from an
inherent-method handle is rejected transactionally.

Finalizers can create an owned `GeneratedModuleBuilder`, add functions and
values from syntax/type handles, and finish it as the virtual-module result.
Internal declarations receive compiler-assigned deterministic names checked
against user and sibling declarations. A deliberately source-visible adapter
uses `compilerGeneratedExportFunction`, which rejects collisions rather than
renaming user-visible API. The MVC-style adapter gate generates a resolved
inherent-method call inside a builder-owned conditional, a typed nullable
generated value, an internal helper, and one explicit export without the
extension assembling source text. Invalid handles and export collisions leave
the candidate unchanged.

`compilerRecordGeneratedExtensionRequest` keeps the builder as AST rather than
rendering and reparsing it. Every published declaration carries the extension
namespace and originating expression span; semantic diagnostics include that
origin trace. The complete builder payload is validated before any declaration
is appended. The older string-returning request remains as a compatibility
path for existing providers.

Recursive providers may record a parsed expression and then return a different
synthesized tree, such as HTML attribute and child arrays. The compiler retains
the immutable request node in a semantic-only set, so its direct-call target,
argument bindings, conversions, and result handle remain available even when
the node is absent from runtime output. Finalizers resolve against the complete
provider-visible declaration set, including imported helper functions. Use
`parserSourceIdentity(cursor)` plus the expression span for a request namespace
that distinguishes otherwise identical imported modules. Request and finalizer
invariant diagnostics include that identity, namespace, and source span.
Name the namespace after `parserSiteKey(cursor)` rather than the span itself:
the span moves with every edit above it.
Resolved function and type handles use compilation-wide canonical identities,
so a generated adapter can retain a target declared in a relative module or a
locked package without depending on a transient per-module declaration index.

Checkpoint/restoration, explicit-span diagnostics, populated generic
substitutions, richer UTF-8 operations, and lazy tokenization remain future API
layers. Deferred requests already receive compact post-resolution call maps
with argument/default/conversion bindings. Compiler-owned generated
declaration references already carry unforgeable hygiene marks. The raw operations are
enough for embedded text containing bytes that are not Abla tokens, while the
base parser remains responsible for `{...}` hand-offs.

### Target assembly providers

Architecture packages can use the same mechanism to own assembly syntax. A
provider such as `$xtensa` parses register operations or instruction blocks and
returns calls to generic typed compiler boundaries:

```abla fragment
trusted noescape extern:"inline-assembly" fun assemblyReadU32(
    template: string,
    constraints: string
): u32

compile fun parseXtensa(cursor: ParserCursor): SyntaxExpression {
    syntaxCall(
        "assemblyReadU32",
        [syntaxString("rsr.intenable $0"), syntaxString("=a")]
    )
}

#compilerRegisterSubparser("xtensa", parseXtensa)
```

`ablac` validates literal templates and constraints plus scalar operand and
result types, but it does not enumerate architecture instructions or
registers. Adding an operation therefore changes only the architecture
package. The package may expose normal Abla functions or a richer
`$architecture` grammar while both lower to ordinary LLVM inline assembly.

Whole ABI leaves put the generic `@naked` annotation on an ordinary Abla
function whose sole expression calls the same `extern:"inline-assembly"`
boundary. `@naked` is a function code-generation property: it is independent
from the architecture provider and from `@export` or other linkage policy. A
naked body accepts no assembly value operands and owns the complete prologue,
return convention, and return instruction. It is intended for context-switch
and interrupt leaves, not individual instructions.

## Parser stack and safety

Subparsers form an explicit stack. Stage 0 enforces a depth limit of 64 and the
shared compile VM bounds execution. Every successful frame returns control at
one unambiguous token position.

HTML interpolation illustrates the stack:

```text
Abla parser
  -> html parser after `$html`
       -> Abla expression parser after `{`
            -> another `$name` parser if requested
       <- html parser at matching `}`
  <- Abla parser after the closing HTML node
```

Braces belong to the HTML provider in this context; the provider explicitly
delegates their contents to Abla. JSON strings and HTML text do not accidentally
activate base-language syntax.

## Determinism and caching

A registry is part of the module parse cache key. Its fingerprint includes the
provider module content, compiled handler IR, compiler API version, granted
capabilities, and transitive parser dependencies. Handlers are deterministic by
default. Filesystem, environment, process, clock, randomness, and network access
require declared capabilities. Filesystem reads have the first deterministic
provider contract: the source request and entry manifest are intersected before
handler evaluation, and every observed path/content pair is journaled. Other
ambient providers remain uncached until they gain equivalent contracts.

The persistent frontend snapshot retains returned syntax and dependency
fingerprints and revalidates journaled files before reuse. The native object
cache stores bounded dual content identities and treats malformed or changed
records as misses.

## What the editor takes from the last build

For `W_SUBPARSER_NOT_EXPANDED`, run `ablac build --project .` from the
project root with the default cache enabled, then reopen the file.
Rebuild after changing an input. For navigation into an argument, bind
it before the invocation. For example, write `val n = step.next()`
and pass `$minutes(n)` so the editor can resolve `next` in ordinary code.

The editor never runs a program's own compile-time code, so a `$name(...)` of a subparser the program or a package registers is
`opaque` there, and so is everything computed from it. A build that has its cache on records, beside the discovery records
(`<cache>/discovery-v1-<compiler>/subparsers/`), what each such invocation expanded to and the declarations the program's compile-time
code generated. The editor uses that record for the invocation, typing it and what follows like any other code, only when everything
it was made from is as it was: the compiler, the entry, each handler's module, the compile inputs the build read, every other module
of the program (the code generated may follow any of them) and the written call's text. An edit to any of them, or a record that is
missing, partial or damaged, leaves the invocation `opaque`. A type taken from a record is marked in the hover answer
(`"fromLastBuild": true` on the invocation): it is the last build's, not this analysis's. Records are small (one per entry module that
has such an invocation) and safe to delete.

## A build the module graph has refused

When the module graph already carries an error (an import that does not resolve, an alias, a strict-import or a package-plan error), the
build runs none of the program's own compile-time code: its subparsers stay unexpanded (as in the editor, which never runs them), no
`#compiler.transform` runs and no module is generated. Only the standard library's subparsers, which are part of the compiler's trusted
base, are expanded, and what is reported is what was found without running code. The parses of such a build are neither reused nor
kept, so a later build of the same modules, with the import fixed, expands them. Two limits:

- A raw-boundary handler (a subparser declared with a raw boundary) runs while the imports are collected, before the graph's errors are
  known; a refused build has already run it.
- A strict-import finding that is settled only after a module is parsed does not stop that module's own compile-time code, because the
  build is not yet refused when the module is parsed.

## Bootstrap API direction

The public `abla/compiler/parser` module exposes `ParserCursor` and
`SyntaxExpression` handles, token/raw operations, base-expression re-entry,
syntax builders, diagnostics, and registration. `$json` and `$html` are
ordinary Abla providers. Both return calls into phase-safe standard-library
models and pass VM/generated-C parity, including `#$name` frozen values.

The self-hosted compiler now uses the same public model. Its staged parser
discovers ordinary `#compilerRegisterSubparser` actions in source order,
executes compile handlers through the Abla evaluator, records owned expansion
ranges, and reparses the base source with those expressions installed. The
stage-1/stage-2 gates cover a syntax-building provider, a nested provider stack
loaded through an import, and the production JSON and HTML providers under
both `$name` and `#$name`.

### Quoted SQL templates

`import "abla/sql"` registers `$sql("SELECT ... ${value}::type")`. The provider
checks a bounded PostgreSQL subset and returns a neutral `SqlStatement` with
separate bound parameters. The [module reference](../stdlib/abla/sql/README.md)
lists syntax, codecs, limits and the optional abla-postgres adapter.

Providers that inspect interpolated strings must distinguish static text from
an interpolated string literal. `parserTemplatePartIsText(cursor, template,
index)` tests whether the indexed child of a parsed `string.template` owns a
`STRING_TEXT` token. Both forms otherwise have `syntaxKind(child) == "string"`.
The query does not evaluate an interpolation. It rejects an invalid template or
part index with `E_STRING_TEMPLATE_PART`. A SQL provider must deconstruct the
parsed template and keep every value child as a runtime bound expression.
