# Diagnostics

This page explains how to read the compiler's error messages, and lists the
codes with what they mean and where the rule is explained.

## Reading a diagnostic

```text
error[E_SEMANTIC]: The first argument to `f` must be `int`, but this value is `string`.
source[semantic]:main.ab:53:54
  --> main.ab:3:15
help: To read a number from text, use `count.parseInt()` from `abla/integer` and handle `null`.
detail: function.argument:f@53:i64:string
```

- `error[CODE]` names the kind of problem. Codes are stable: tests and tools
  match on them, and so can you.
- For a semantic error, look up the more precise code in the tables below.
  When the compiler explains the error in a sentence, the code appears on
  the final `detail:` line, after any help and notes. In this example,
  `function.argument` identifies the rule, `f` the function, `53` the
  argument's byte offset and `i64:string` the expected and actual types.
  Other errors still show the code on the first line without a separate
  `detail:` line. Both forms can appear in the same build.
- `source[phase]:file:begin:end` locates it as a range of **byte offsets**
  in the file, for tools. The phase is `parser`, `semantic`, `eval` and so
  on. The `-->` line after it gives the same place as `file:line:column`
  (columns count characters, from 1); it is left out when the file can't be
  read, as for a generated module.
- `help:` lines, when present, suggest a fix.
- `note:` lines give a second place that explains the error, each with its
  own `source[...]` record and `-->` line: where a duplicate name is first
  declared, where a moved value was moved, what a borrow comes from, the
  variable that outlives a region, or the standard library declaration that
  only trusted code may use. The place can be in another file. The editor
  shows these as the diagnostic's related locations (analyze `related`).
- `context[...]` lines add the module or declaration involved.
- The last line counts the errors per phase:
  `Build failed: 0 parser, 0 extension, 1 semantic, 0 IR, 1 total error(s)`.
  For the same error, `ablac check` starts the line with `Check failed`.
  IR failures and legacy output keep `LLVM compilation failed`. If every error
  comes from a failing `#` site, the last line reads `compile-time evaluation failed: 1 error(s)` ([compile-time.md](compile-time.md#diagnostics)).

A sentence uses the type as you write it, such as `int?` or `Box<int>`.
Details and analysis records use canonical spelling. Here `int` is `i64`, a nullable
type is `nullable:T`, a function type is `function:(i64)->i64`, and a
generic's instance is `Box<i64>` (its own body's type parameter is `T`). An
expression whose type couldn't be worked out shows as `unknown`; such errors
usually follow from an earlier one.

When several errors are reported, fix the first one and build again: later
errors often follow from it.

### Scripts that read diagnostics

If your script matches the old headline or help text, put
`--diagnostic-format=legacy` **before the command**. For example, run
`ablac --diagnostic-format=legacy build main.ab` or
`ablac --diagnostic-format=legacy --emit-llvm main.ab`. This restores the
previous layout and help. The default is `--diagnostic-format=human`.

Both formats use the same error counts, source ranges and exit status.
For automation, match the codes or use the analysis service. Wording can
change. The option leaves analysis JSON and editor diagnostics unchanged.

## Parser: `E_PARSE_*`

A parse error stops the build after the parser, so a file with one reports
only its parse errors.

| Code | Message |
|---|---|
| `E_PARSE_EXPECTED_TOKEN` | expected token `X`, found `Y` |
| `E_PARSE_EXPRESSION` | expected an expression, found `X` |
| `E_PARSE_STATEMENT_SEPARATOR` | expected a newline, `;`, or `}` after statement |
| `E_PARSE_TOP_LEVEL_DECLARATION` | expected a top-level declaration or compile expression: statements must be inside a function |
| `E_PARSE_NESTING` | expressions and blocks are nested more than 2400 levels (each expression and each block counts one: about 1200 nested blocks), or an `else if` chain has more than 2500 links, or a chain of calls has more than 2500 (a `.a()` counts as two), or string interpolations are nested more than 1200 levels; a stack the system holds under 38.5 MiB lowers these, and the message then names the stack limit (448 levels at 8 MiB); the only error reported for the file (not a stack overflow) |
| `E_PARSE_PARAMETER_SEPARATOR`, `E_PARSE_ARGUMENT_SEPARATOR`, `E_PARSE_ARRAY_SEPARATOR` | a missing `,` |
| `E_PARSE_INDEX_LIST` | `a[1, 2]`: an index takes one value. `[[1, 2] [3, 4]]` without the comma between its lists reads as one too |
| `E_PARSE_UNCLOSED_DELIMITER` | an unclosed `(`, `[` or `{` |
| `E_PARSE_UNTERMINATED_COMMENT` | a block comment reaches the end of the file with no matching `*/` |
| `E_PARSE_SOURCE_TOO_LARGE` | a source file of 256 MiB or more: the compiler's tokens name offsets below that |
| `E_PARSE_STRING_PART` | a malformed string or template |
| `E_PARSE_INVALID_UTF8` | a quoted string contains a byte sequence that isn't UTF-8 |
| `E_PARSE_RAW_OPEN_LINE` | the opening `"""` of a multiline raw string is followed by text on the same line |
| `E_PARSE_RAW_CLOSE_LINE` | the closing `"""` of a multiline raw string doesn't stand on its own line |
| `E_PARSE_RAW_INDENT` | a nonblank content line is indented less than the closing delimiter |
| `E_PARSE_RAW_UNTERMINATED` | a raw string is missing the closing `"""` |
| `E_PARSE_EXTENSION_RECEIVER` | an extension's receiver type isn't followed by `.name` (e.g. an unclosed `array<int`) |
| `E_PARSE_ELVIS` | Kotlin's `?:`: Abla writes it `??` ([null-safe operators](language.md#null-safe-operators)) |
| `E_PARSE_INVALID_ESCAPE` | an unknown backslash escape in a string, a `\x` without 2 hex digits, or a `\u` that isn't a Unicode code point ([language.md](language.md#lexical-structure)) |
| `E_PARSE_INTEGER_RANGE` | an integer literal larger than 18446744073709551615, the largest `u64` (up to that it keeps its bits; above 9223372036854775807 it is the `int` with those bits, which `u64(...)` reads as written) ([language.md](language.md#lexical-structure)) |
| `E_PARSE_INVALID_HEX` | a hexadecimal literal with no digit (`0x`, `0x_`) |
| `E_PARSE_INVALID_OCTAL` | an octal literal with an `8` or `9`, or with no digit (`0o`) |
| `E_PARSE_CHAR_EMPTY`, `E_PARSE_CHAR_LENGTH`, `E_PARSE_CHAR_NON_ASCII`, `E_PARSE_CHAR_UNTERMINATED` | a character literal (`'a'`) that is empty (`''`), holds more than one character, is not one ASCII byte (`'é'`, `'\u{e9}'`: use a string), or has no closing `'` on its line ([language.md](language.md#lexical-structure)) |
| `E_PARSE_ENUM_EMPTY`, `E_PARSE_ENUM_DUPLICATE_NAME`, `E_PARSE_ENUM_DUPLICATE_VALUE`, `E_PARSE_ENUM_RANGE`, `E_PARSE_ENUM_UNDERLYING`, `E_PARSE_ENUM_VALUE`, `E_PARSE_ENUM_VARIANT`, `E_PARSE_ENUM_VARIANT_DATA`, `E_PARSE_ENUM_SEPARATOR` | an `enum` declaration with no variants, a repeated variant name or number, a number its integer type does not hold, a type that is not an integer type, a number that is not an integer literal, a variant named `fromValue`, a variant with data, or variants with no `,` or new line between them ([language.md](language.md#enums)) |
| `E_PARSE_WHEN_SUBJECT`, `E_PARSE_WHEN_COMMA`, `E_PARSE_WHEN_ELSE`, `E_PARSE_WHEN_ARMS` | in a `when` without a value, an `is` arm that names no value, several conditions with commas, an arm after `else`, or no condition at all ([language.md](language.md#control-flow)) |
| `E_PARSE_DESTRUCTURE_NAMES`, `E_PARSE_DESTRUCTURE_VALUE`, `E_PARSE_DESTRUCTURE_NESTED`, `E_PARSE_DESTRUCTURE_TYPE`, `E_PARSE_DESTRUCTURE_SCOPE`, `E_DESTRUCTURE` | a destructuring `val (a, b) = value` that names fewer than two values, has no value, holds another pattern or a typed name, or stands at the top level of a file (it is a statement of a body); and one that does not fit: a value that is not a class, a count of names that differs from the class's fields, a nullable value, a resource or borrowed field, a type not known where it is written ([language.md](language.md#destructuring)) |
| `E_PARSE_ASSIGNMENT_TARGET` | the left side of `=` can't be assigned (a `?.` chain is not a place) |
| `E_PARSE_COMPOUND_ASSIGNMENT_TARGET` | the left side of `+=` etc. contains a call ([language.md](language.md#expressions-and-operators)) |
| `E_PARSE_LOGICAL_ASSIGNMENT_TARGET` | the left side of `&&=` or `\|\|=` is neither a name nor a field |
| `E_PARSE_TRAILING_LAMBDA_TARGET` | a trailing lambda after something that can't be called |
| `E_PARSE_DISCARDED_LAMBDA` | a bare lambda is used as a statement and its value is discarded. Call it, assign it, or use a control-flow block for statements intended to run immediately. |
| `E_PARSE_CAST_TYPE` | `as?` isn't followed by a class name |
| `E_PARSE_LOOP_LABEL` | `break@` or `continue@` isn't followed immediately by a label |
| `E_PARSE_PRIVATE_TARGET` | `private` modifies a declaration. It can't modify an import, compile-time action or `extend` block. |
| `E_PARSE_CLASS_MEMBER` | a class body contains something other than a method or a `val name: T by lazy { ... }` ([lazy values](language.md#lazy-values-by-lazy)) |
| `E_PARSE_MISSING_INITIALIZER` | a top-level `val` or `var` with no value: write `val name = value`, or `val name by lazy { value }` |
| `E_PARSE_MISSING_BODY` | a top-level function or `compile fun` with no body (`fun f(): int` and nothing after it): write `= value` or `{ ... }`, or declare a foreign function with `extern:"c"` |
| `E_PARSE_DELEGATED_PARAMETER` | `by` on a function's parameter, or on a constructor parameter that isn't `val`/`var`: only a class property is delegated ([delegated properties](language.md#delegated-class-properties)) |
| `E_PARSE_RESOURCE_DECLARATION` | `resource` before something other than `class` |
| `E_PARSE_ANNOTATION`, `E_PARSE_ANNOTATED_DECLARATION` | a duplicate annotation, or one not followed by a declaration |
| `E_PARSE_UNROLL_COUNT`, `E_PARSE_UNROLL_TARGET` | an `@unroll(n)` count that is not a whole number from 1 to 9999, a line end before the count, or other text after it (spaces and comments, also over several lines, are allowed; after the count, a line end outside comments and strings, or the end of the file, before `)` is `E_PARSE_EXPECTED_TOKEN`); or `@unroll` not followed by a loop |
| `E_PARSE_KERNEL_BUFFERS_COUNT` | a `KernelBuffers<B, N>` whose N is not a literal from 1 to 8 |
| `E_PARSE_DEFER_BODY`, `E_PARSE_REGION_BODY`, `E_PARSE_SUSPENDING_BODY` | `defer`, `region`, `generator`, `task` or `thread` without a block |
| `E_PARSE_DECLARATION_BLOCK_*` | a malformed [declaration block](compile-time.md#declaration-blocks) |
| `E_PARSE_*_PROGRESS` | the parser couldn't continue at that point; see the previous error |

A block with no closing brace reports `E_PARSE_EXPECTED_TOKEN`. Close the
block with `}`.

```abla error
fun main {
// error: E_PARSE_EXPECTED_TOKEN
// error: help: close the construct
```

A missing operand reports `E_PARSE_EXPRESSION`. Add the operand or remove
the operator.

```abla error
fun main: int = (1 +)
// error: E_PARSE_EXPRESSION
// error: The `+` operator needs a value on its right.
```

Two statements on one line need a separator.

```abla error
fun main {
    val first = 1 val second = 2
}
// error: E_PARSE_STATEMENT_SEPARATOR
// error: help: Put the next statement on a new line
```

Put a call that runs when the program starts inside `fun main`.

```abla error
println("hello")
// error: E_PARSE_TOP_LEVEL_DECLARATION
// error: help: Put executable statements inside
```

Close a block comment with `*/`, or use `//` for a single line.

```abla error
/* comment
// error: E_PARSE_UNTERMINATED_COMMENT
// error: help: close the comment with
```

In a [multiline raw string](language.md#lexical-structure), put the opening
and closing delimiters on their own lines. Here, `text` must move to the
next line.

```abla error
val message = """text
    """
// error: E_PARSE_RAW_OPEN_LINE
```

The closing delimiter can't follow text on a content line.

```abla error
val message = """
    text"""
// error: E_PARSE_RAW_CLOSE_LINE
```

Indent content at least as far as the closing delimiter. In this example,
add another space before `text` or move the closing delimiter to the left.

```abla error
val message = """
   text
    """
// error: E_PARSE_RAW_INDENT
```

Add a closing delimiter to finish a raw string.

```abla error
val message = """text
// error: E_PARSE_RAW_UNTERMINATED
```

For a byte that isn't text, write a byte escape such as `\xFF` in an
ordinary string. For example, this command puts a literal invalid UTF-8 byte
inside the quotes, so building `invalid.ab` reports
`E_PARSE_INVALID_UTF8`.

```sh
printf 'fun main { val text = "\377" }\n' > invalid.ab
```

A bare lambda won't run by itself. Use an `if` or loop block for statements
that should run immediately, or call the lambda as `{ 42 }()`.

```abla error
fun main: int {
    { 42 }
    0
}
// error: E_PARSE_DISCARDED_LAMBDA
```

Give a conditional cast a class name after `as?`.

```abla error
fun main: int = 1 as? 2
// error: E_PARSE_CAST_TYPE
```

For an unlabeled break, write `break`. A labeled break must name an
enclosing loop, as in `break@outer`.

```abla error
fun main {
    while (true) { break@ }
}
// error: E_PARSE_LOOP_LABEL
```

Remove `private` from an import. Use it on the declaration you want to hide.

```abla error
private import "abla/io"
fun main {}
// error: E_PARSE_PRIVATE_TARGET
```

## Names, calls and types

| Code | Meaning |
|---|---|
| `identifier:<name>@<offset>` | no variable, parameter or declaration of that name is visible |
| `call.target:<name>` | no function of that name |
| `function.arity:<f>`, `method.arity:<T>.<m>@<offset>`, `constructor.arity` | wrong number of arguments |
| `method.unknown:<T>.<m>` | `T` has no method `m` (a help line names the standard module to import when one declares it, e.g. `abla/text` for `string.trim`) |
| `function.argument:<f>@<offset>:<expected>:<actual>`, `method.argument`, `constructor.argument` | an argument of the wrong type; a help line says when the argument is a closure that changes its captures (`mut:function:...`: declare the parameter `var g: FnMut(...) -> T`) or consumes them (`own g: FnOnce(...) -> T`) |
| `function.result:<f>:<declared>:<actual>`, `method.result` | the body's value doesn't match the declared result type ([language.md](language.md#void-and-never)) |
| `return.type@<offset>:<expected>:<found>` | a `return` value doesn't match the result type. The help names the type to return and may suggest a conversion. A closure that changes its captures needs a `FnMut(...) -> T` result. |
| `member:<Type>.<name>` | no such property or method; `member:nullable:...` means the receiver may be `null` |
| `safe-call.non-null:<T>` | `?.` on a value that is never `null`: use `.` ([null-safe operators](language.md#null-safe-operators)) |
| `null-default.non-null:<T>` | `??` after a value that is never `null`, so the default is never used |
| `result.propagate-type:<T>` | `??` on a `Result` or `ResourceResult` `T`: `result ?? return` is only for a function whose result is a `Result<R>` ([results](stdlib/result.md#propagation-result--return)); for a default write `result.valueOrNull() ?? default` |
| `result.propagate-subject:<T>` | a bare `x ?? return` in a function that returns a `Result<R>`, where `x` is no `Result` (a nullable, a `ResourceResult`): for a nullable write `x ?? return failed<R>(code, message)` |
| `null-default.type:<T>:<U>` | `a ?? b` where `b`'s type isn't `a`'s non-null type `T` (an integer literal is an `int`: write `i32(0)`) |
| `local.initializer:<name>` | an initializer doesn't match the declared type |
| `integer.narrowing:<where>@<offset>:<expected>:<actual>` | an `int` where a narrower integer is stored or passed (an argument, a declared local's initializer, an assignment, an array element or a result) that is not a literal that fits: convert it, e.g. `u8(value)` |
| `assignment.type:<name>@<offset>` | an assigned value doesn't match the variable's type |
| `logical.assignment.bool`, `logical.assignment.target` | `&&=` and `\|\|=` require a mutable Boolean local or ordinary Boolean field and a `bool` right-hand side |
| `assignment.immutable`, `global.immutable`, `field.immutable`, `member.immutable` | assigning a `val` |
| `library.program-global:<name>@<offset>` | standard-library code names a program's global `val` or `var` ([modules](language.md#modules-and-imports)) |
| `global.initialization-cycle:<a>-><b>->...<a>` | top-level initializers that depend on each other, directly or through functions ([language.md](language.md#values-and-variables)) |
| `local.duplicate`, `local.shadows-parameter`, `local.uninitialized-type`, `local.uninitialized-val` | see [values and variables](language.md#values-and-variables) |
| `symbol.duplicate:<name>@<offset>:<files>` | two declarations with the same name and parameter types. When they are in two modules, a `note:` per module names the import that brings it in (once per pair of modules), and `help:` says how to keep them apart: alias one import, or [remap](packages.md#import-remaps) one module to the other |
| `class.as-value:<name>@<offset>` | a class named where a value goes (`val x = A`, `take(A)`): write the constructor call `A(...)` |
| `main.parameters` | `main` takes parameters: the platform calls it with none. Read the arguments with `processArgumentCount()` and `processArgument(i)`; the editor offers the fix ([language.md](language.md)) |
| `kernel.name:<name>` | a `@kernel` entry whose name starts with `abla_`, a prefix of the compiler's own symbols |
| `symbol.lowered:<name>:<other>:<built name>@<offset>` | two declarations the built program would name alike: an extension `fun T.n` is the function `extension_T_n` there and a class's method `C.m` is `C_m`, so a function spelled like one (or two such names split differently around `_`) would be the same function; so would a function shaped like a lambda's name, `lambda_<begin>_<end>_<n>` (alone, after a `_`, or before `__`). Rename one |
| `call.overload-ambiguous`, `call.overload-no-match` | see [overloads](language.md#overloads-and-operator-functions) |
| `arithmetic.type@<offset>:<left>:<right>`, `bitwise.type`, `comparison.type`, `logical.type`, `unary.boolean` | operand types that don't fit the operator ([integers](language.md#integers)); `<`, `<=`, `>`, `>=` take numbers and strings only |
| `division.zero@<offset>` | an integer divisor that is always zero ([integers](language.md#integers)) |
| `string.interpolation:<type>` | a value a template can't insert ([strings](language.md#lexical-structure)); for a class the help says to implement `Text` (`import "abla/text/render"`, `class P(...) : Text` with `fun text(): string`), and the editor has a fix that writes it |
| `array.element-type`, `index.type`, `index.receiver` | array literal and indexing errors; `m[k]` on a Map is `index.receiver`, whose help names `m.get(k)` |
| `append.*`, `truncate.size`, `clear.arity`, `filledArray.*`, `slice.*` | array and string method errors ([arrays](language.md#arrays)) |
| `map.untyped`, `map.key-type`, `map.<method>.*` | [Map](language.md#maps) errors |
| `type.underlying`, `type.constructor-*` | [nominal type](language.md#nominal-types) errors |
| `if.condition`, `while.condition`, `do-while.condition`, `for.source`, `range.bound-type` | control-flow operands of the wrong type |
| `unroll.trip-count` | `@unroll` (no count) on a loop without a constant trip count: only a `for` over integer-literal bounds unrolls fully |
| `when.non-exhaustive`, `when.duplicate`, `when.else-last`, `when.else-duplicate`, `when.empty` | see [control flow](language.md#control-flow) |
| `break.outside-loop`, `continue.outside-loop`, `return.outside-function` | control transfer outside its construct |
| `E_NAMED_ARGUMENT_UNKNOWN`, `_DUPLICATE`, `_ORDER`, `_REQUIRED`, `_TARGET`, `_ARITY` | named-argument errors ([functions](language.md#functions)) |
| `call.not-function:<name>` | a call by a name that a local or field holds, not a function, while the top-level name is a function value: rename one |
| `E_PACKAGE_SUBPATH_INVALID` | a package subpath that is absolute, has an empty, `.`, `..` or `.git` part, or goes through a symbolic link ([packages.md](packages.md#subpaths)) |
| `E_PACKAGE_SUBPATH_MISSING` | no module at that subpath of the package; it says where it looked |
| `E_PACKAGE_SUBPATH_PRIVATE` | the package has `[exports]`, and that subpath isn't in it |
| `E_NAMED_ARGUMENT_HIDDEN` | a default left out of a named call calls a constructor or foreign function that a local or function-typed field in the caller hides, and its type has a type parameter no earlier parameter gives: pass the argument |
| `E_NAMED_ARGUMENT_DEFAULT_CYCLE` | a class's default builds the class again (`class P(val y: P = P())`, also through other classes and when generic), or a function's or method's default calls it again with a named argument (`fun f(a: int, b: int = f(a = 1))`): every call that leaves the parameter out would expand the default for ever. Pass a value or break the cycle; a default counts wherever it is written, also in an `if` or `when` branch |
| `E_NAMED_ARGUMENT_DELEGATED` | a constructor argument names a delegated property, whose delegate comes from its `by` ([delegated properties](language.md#delegated-class-properties)) |
| `field.extension-owner:<T>` | an extension field on a type with no object to hold it: a scalar, string, array, nominal type or interface ([extension fields](language.md#extension-fields)) |
| `field.extension-shadows:<T>.<f>` | an extension field named like a field or method of its class |
| `field.extension-untyped:<T>.<f>`, `field.extension-default:<T>.<f>`, `field.extension-delegate:<T>.<f>` | an extension field without a type, without a default, or with a delegate |
| `field.extension-type:<T>.<f>:<expected>:<actual>` | an extension field's default of another type |
| `field.extension-resource:<T>.<f>` | an affine extension field (a resource, `Shared`, `Weak`, `Mutex`) on a class that isn't affine |
| `field.extension-reassigned:<T>.<f>` | a second assignment of an extension `val` (at run time; `E_EVAL_EXTENSION_REASSIGNED` under `#`) |
| `name.private:<name>:<module>`, `E_NAME_PRIVATE` | another module's `private` declaration used here (through an alias: `E_NAME_PRIVATE`) ([modules](language.md#modules-and-imports)) |
| `private.export:<f>` | `@export` on a `private` function |
| `export.local-unbound:<symbol>` | an `@exportLocal` function whose name no `extern:"c"` declaration of the build declares, so nothing could call it ([language.md](language.md#trusted-native-implementations)) |
| `extern.conflict:<symbol>@<offset>:<first>:<second>` | declarations of one C symbol disagree on arity or a pointer, integer or floating-point kind. Native calls may differ in width or ignore the result with `void`. Wasm requires matching lowered types. Check both [native declarations](language.md#native-declarations) against the C header. |
| `extern.cstring-result:<symbol>` | `cstring` is for arguments. Declare a pointer result, check for null and copy NUL-terminated text with `nativeCString` while the pointer is valid. |
| `extern.type:<symbol>:<type>` | an `extern:"c"` declaration has a parameter or result type that no C call carries, on any target. Numbers, `bool`, `char`, pointers, nominal types and enums work, `cstring` as a parameter and `void` as a result ([native declarations](language.md#native-declarations)). |
| `extern.export-mismatch:<symbol>@<offset>:<what>:<extern file>:<export file>@<offset>` | an `extern:"c"` declaration and an `@export` of the same symbol in one program with different signatures; `<what>` is `parameters:<declared>:<defined>`, `parameter<n>:<declared>:<defined>` or `result:<declared>:<defined>` ([language.md](language.md#trusted-native-implementations)) |
| `interface.missing-member:<I>.<m>:<C>` | a class conforms to an interface, and no method, extension function or default body of the interface answers its member `m` ([interfaces](language.md#interfaces)) |
| `interface.member-signature:<I>.<m>:<C>:<type>` | the class's method (or extension function) `m` takes other parameter types or modes, or returns another type, than the interface member's `<type>` |
| `interface.member-untyped:<I>.<m>` | an interface member without a body and without a result type |
| `interface.unknown:<C>:<name>`, `interface.duplicate:<C>:<I>` | a class's conformance list (or an `extend`) names something that isn't an interface, or an interface the class already conforms to |
| `interface.extend-unknown:<name>` | `extend` names something that isn't a class |
| `interface.resource-into-plain:<I>:<C>` | a resource class conforming to a plain interface, whose values copy freely |
| `interface.affine-into-plain:<I>:<C>` | a class a resource field makes affine (a resource, an array or map of them, or another such class, also through a generic's type argument) conforming to a plain interface, behind which the resource would never be dropped |
| `type.missing:<name>` | a parameter, result or global of this name has a `:` with no type after it |
| `type.unknown:<name>` | a type a class field, a function or method parameter or result, a global or an interface member writes that nothing declares or imports (also when nothing uses the declaration) |
| `interface.cast:<from>:<to>` | `x as? C` where `C` doesn't conform to `x`'s interface, so the cast could never succeed |
| `interface.inheritance-cycle:<I>` | an interface extending itself, directly or through its parents |
| `interface.inheritance-resource:<I>:<parent>` | a resource interface extending a plain one, or a plain one a resource one |
| `interface.member-conflict:<I>.<m>:<parent>` | an interface declaring a parent's member again with another signature |
| `interface.default-ambiguous:<m>:<C>` | two interfaces the class conforms to, neither extending the other, give `m` a default, and the class has no method of its own |
| `interface.plain-into-resource:<I>:<C>` | a class that isn't a resource conforming to a resource interface |
| `interface.sealed-foreign:<I>:<name>` | a class (or `extend`, or interface) in another module than the sealed interface `I` joining it |
| `when.is-type:<subject>:<type>` | a `when` arm `is T` where `T` isn't a class conforming to the subject's interface, or an interface extending it |
| `interface.drop-member:<I>` | an interface declaring `drop`, which is each resource class's own |
| `interface.cast-resource:<I>` | `as?` on a resource interface's value, which would leave two owners (not supported yet; a `when` arm `is A` sees it as its class without moving it) |
| `interface.no-witness:<I>:<class>` | at run time: a call through an interface on an instance of a class with no witness for it (the dispatch fallback; no program reaches it today) |
| `E_COMPILER_TRANSFORM_INTERFACE` | `compiler.declareInterface` or `compiler.addConformance` outside a transform, or without its handle and names ([compiler API](compiler-api.md#interfaces)) |
| `E_PARSE_NOT_YET_SUPPORTED` | reserved syntax: a `where` clause, `const` type parameters, a `sealed class`, `internal` |
| `generic.cannot-infer:<f>:<T>` | nothing at a call binds type parameter `T`: write the type arguments out (`f<int>(…)`) or give the result an expected type ([generics](language.md#generics)); a class's generic method is named by its class (`Bag.remap`) |
| `generic.cast-arguments:<C>` | `x is C` (or `x as? C`, an `is C` arm) names a generic class without type arguments, and the type of `x` is not a type `C` conforms to: write them (`x is C<int>`) |
| `generic.arity:<f>:<expected>:<written>` | the wrong number of type arguments written out, or a generic class's type with the wrong number; at a generic method's or extension's call, the type arguments written name only the parameters the receiver's type doesn't fix |
| `generic.instantiation-depth:<f>` | `f`'s instances make ever larger instances (`f(Box(x))` in `f`) |
| `generic.overload:<f>` | a generic function sharing its name (and receiver) with another function |
| `generic.bound:<f>:<T>:<type>:<interface>` | a type argument that fails its bound ([bounds](language.md#bounds)); the diagnostic names the actual type and the bound, such as `generic.bound:greater:T:bool:Ordered` |
| `generic.bound-not-interface:<f>:<T>:<bound>` | a type parameter's bound that names no interface |
| `generic.interface-method:<I>.<m>` | an interface's method with type parameters of its own: a call through an interface value would need each class's instance for each type argument ([generic methods](language.md#generic-methods)) |
| `generic.method-shadows:<C>.<m>:<T>` | a method's type parameter named like one of its class's |
| `generic.reference:<f>` | a generic function used as a value rather than called |
| `const.argument:<f>:<n>` | `f`'s `n`th parameter is `const`, and the call passes neither a literal nor a const parameter of its own function: an expression, a local or an ordinary parameter (recursion passing `n - 1` included) ([const parameters](language.md#const-parameters)) |
| `const.argument-type:<f>:<n>:<type>` | the literal passed for `f`'s `n`th parameter, a const `<type>` (`i64` or `bool`), is of the other type |
| `const.copies:<f>:<limit>` | the program's calls of functions with const parameters ask for more than `<limit>` copies in all; the first call past it is named |
| `const.reserved:<name>` | a declaration whose name contains `__abla_const_`, the infix of const parameters' copies |
| `const.function-value:<f>` | a function with const parameters used as a value rather than called: each call names a copy of its own |
| `const.type:<f>:<p>:<type>` | a const parameter of a type other than `int` or `bool` |
| `const.default:<f>:<p>` | a const parameter with a default |
| `const.site:<f>` | a const parameter of a method, an extension function or a class: only top-level functions take them |
| `const.overloaded:<f>` | a function with const parameters sharing its name with another function |
| `const.shadowed:<f>:<p>` | a local, lambda parameter or loop variable in `f`'s body named like its const parameter `p` |
| `E_COMPILER_GENERIC_INSTANTIATE` | `compiler.instantiate` of something that is no generic class or function, or with the wrong number of type arguments ([compiler API](compiler-api.md#generics)) |
| `context[generic-instance]: <instance>` | a record after a diagnostic placed in a generic's body: the instance (`twice<Ticket>`) in which it is an error |
| `native.trust:<f>` | calling a trusted function from untrusted code ([trusted code](language.md#trusted-native-implementations)) |
| `native.runtime-internal:<f>` | calling one of the runtime's address intrinsics or field-slot accessors outside `abla/runtime`, trusted or not ([trusted code](language.md#trusted-native-implementations)) |
| `noinline.*`, `naked.*`, `section.*`, `wasmImport.*`, `inline-assembly.*` | misused [annotations](language.md#annotations) |
| `E_EXPORT_ANNOTATION`, `E_EXPORT_SIGNATURE_UNSUPPORTED`, `E_EXPORT_TARGET_CAPABILITY` | an export with a bad name or a signature the foreign ABI can't express |

```abla error
fun add(a: int, b: int): int = a + b

fun main: int = add(1, "two")
// error: function.argument:add
```

An explicit `return` also has to match the declared type.

```abla error
fun main: int {
    return "42"
}
// error: return.type@
// error: This `return` must provide `int`
```

## Ownership and borrowing

`ownership.*`, `E_BORROW_CONFLICT`, `resource.*`, `move.*`, `shared.*`,
`weak.*`, `mutex.*` and `cell.*` codes are explained, with their usual fixes,
in [ownership.md](ownership.md#reading-ownership-diagnostics).
`E_DELEGATE_*` and `E_NOT_DELEGATED` are in
[language.md](language.md#diagnostics).

| Code | Meaning |
|---|---|
| `E_BORROW_CONFLICT` | a change to an owner would invalidate a borrower that's still used later. Finish using the borrower first. |
| `E_OWNERSHIP` | a move leaves the value or a part of it unavailable, or a closure that can run only once is called again. The dotted reason identifies which. |
| `E_DEFINITE_ASSIGNMENT` | a variable may be read along a path that didn't assign it. Initialize it or assign it in every branch. |

```abla error
class Counter(var value: int)

fun main: int {
    val counter = Counter(0)
    val view = counter
    counter.value = 1
    view.value
}
// error: E_BORROW_CONFLICT
// error: help: finish using the borrower
```

```abla error
resource class Ticket(val seat: int)
fun consume(own ticket: Ticket): int = ticket.seat

fun main: int {
    val ticket = Ticket(1)
    consume(move(ticket))
    ticket.seat
}
// error: E_OWNERSHIP
// error: ownership.use-after-move
```

```abla error
fun main: int {
    var answer: int
    answer
}
// error: E_DEFINITE_ASSIGNMENT
// error: assignment.unassigned
```

## Transactions

`stm.outside-atomic`, `stm.effect:<effect>`, `stm.resource`,
`stm.value:<type>`, `stm.outside-mutation`, `stm.control:return` and `stm.orElse-type` are
explained in [language.md](language.md#what-a-transaction-may-do).
A misused `TVar` is reported as any generic class's is (`TVar<T>` of
`abla/stm`, with a constructor of one argument, `getValue()` and
`setValue(value)`), naming its instance as `TVar<i64>`:
`generic.cannot-infer:TVar:T`, `method.unknown`, `method.arity`,
`method.argument`. `annotation.reserved:<name>` is an annotation only the
standard library may use (`__abla_runtime_value`).

## Regions

| Code | Meaning |
|---|---|
| `region.result:<type>` | a region produces something other than a scalar |
| `region.escape:<how>` | a region-owned value is assigned, appended or stored outside the region |
| `region.control:<return/break/continue>` | a jump out of a region body |
| `region.call-retention:<f>`, `region.indirect-call-retention`, `region.parameter-retention`, `region.receiver-retention` | a call that may keep a region-owned value |
| `region.noescape-effect:<f>` | a function declared `noescape` that does keep an argument |

See [regions.md](regions.md).

## Generators, tasks and threads

`defer.*`, `generator.*`, `yield.*`, `await.*`, `task.*` and `thread.*` are
listed in [concurrency.md](concurrency.md#diagnostics).

## Compile time

| Code | Meaning |
|---|---|
| `E_EVAL_EXPRESSION` | a compile-time evaluation failed; the message names the expression, and a `source[eval]` record with its `-->` line gives its file, line and column |
| `E_EVAL_STEP_LIMIT` | an evaluation ran past the step limit |
| `E_EVAL_STRING_TOO_LONG` | a string joined at compile time would be longer than a string may be (in the editor, longer than its evaluation budget) |
| `E_EVAL_MEMORY_LIMIT` | in the editor, a standard handler's evaluation held more than `ABLA_ANALYSIS_EVAL_MEMORY_KB` (default 1 GiB) |
| `E_EVAL_DIVISION_BY_ZERO` | an integer division or remainder by zero under `#` ([integers](language.md#integers)) |
| `E_EVAL_OUT_OF_BOUNDS` | an index or slice out of bounds, or a negative `truncate` or `filledArray` count, under `#`, with the run-time panic's message |
| `E_EVAL_STACK_DEPTH` | compile-time recursion nested deeper than the compiler's stack allows ([limits](compile-time.md#limits)) |
| `compile.effect-denied`, `compile.capability-not-authorized`, `compile.capability-unknown` | [capabilities](compile-time.md#capabilities-files-environment-processes-network) |
| `E_COMPILE_NATIVE_DENIED` | compile-time code reached something its module was not granted (trusted code, or a transform changing the standard library without `transform.library`); the message names the capability ([capabilities](compile-time.md#capabilities-files-environment-processes-network)) |
| `compile.value-runtime:<name>` | run-time code reads a `compile val`/`compile var` |
| `compile.result: ...` | a `#` result that can't become a program value |
| `declaration.block.compile-only` | a declaration block in run-time code |
| `subparser.unknown:<name>` | `$name` is not registered by any imported module; the help names the usual import (`abla/json` for `$json`) |
| `E_EXT_SUBPARSER_REGISTRATION`, `E_EXT_SUBPARSER_COLLISION` | a bad or duplicate `$name` registration ([subparsers.md](subparsers.md)) |
| `E_SUBPARSER_INVOCATION`, `E_SUBPARSER_FAILURE` | a subparser handler failed or reported an error |
| `E_EXT_GENERATED_MODULE_REQUEST`, `E_EXT_GENERATED_SEMANTIC`, `E_EXT_GENERATED_PROVENANCE`, `E_EXT_NAMESPACE_*` | a generated module was rejected |
| `E_EXT_FINALIZER_RESULT`, `E_GENERATED_EXTENSION_FINALIZER` | an extension finalizer failed or returned the wrong thing |
| `E_EXT_FUNCTION_HANDLE_*`, `E_EXT_EXPRESSION_HANDLE_INVALID` | a reflection handle that is unknown, out of range or of the wrong kind ([compiler-api.md](compiler-api.md)) |
| `E_EXT_TYPED_QUERY_BEFORE_RESOLUTION`, `E_REACTIVE_*` | typed reflection asked too early, or an invalid lifted function |
| `E_COMPILER_TRANSFORM_*` | a `compiler.transform` handler or its body/annotation changes were rejected |
| `E_COMPILER_TRANSFORM_RUNTIME` | a transform asked to change a runtime function (`abla/runtime`), which it never may ([transforms](compiler-api.md#transforms-changing-the-program)) |
| `E_COMPILER_TRANSFORM_PROGRAM` | a transform or `#` site of a dependency asked to change a function or class of another package without the `transform.program` grant, also through a generated module's extension of a type of another package ([grants per package](compile-time.md#grants-per-package)) |
| `E_COMPILER_TRANSFORM_GRANTS` | a transform asked to install a body with compile-time code (`#`, `$`) into a function whose file has grants the transform does not ([grants per package](compile-time.md#grants-per-package)) |
| `E_COMPILER_EDIT_CONFLICT` | two transforms gave one function different bodies; the message names both ([transforms](compiler-api.md#transforms-changing-the-program)) |
| `E_COMPILER_EDIT_TARGET` | a transform's change to another module names no declaration, or more than one |
| `E_COMPILE_EDIT_FIXPOINT` (`compile.edit-fixpoint`) | compile-time code changed the program in each of 8 rounds of lowering; the message lists the last round's edits ([committing changes](compile-time.md#committing-program-changes)) |
| `E_INDEPENDENT_MODULE_*` | a misused independent module ([programmable-builds.md](programmable-builds.md)) |
| `E_CONTRACT_CALL_NOT_CONSUMED` | a [contract](language.md#contract-imports) call left in the program |
| `E_IMPORT_ALIAS_MEMBER_AMBIGUOUS` | an import alias names a member two nested exports of a facade both provide: import it from the module that defines it |

## Modules and packages

| Code | Meaning |
|---|---|
| `E_NO_MAIN` | the entry module has no `fun main` |
| `E_IMPORT_NOT_FOUND` | an imported file doesn't exist; the message names the path it looked for |
| `E_IMPORT_INTERNAL` | an import names a standard-library file that isn't a module's entry, by its path; import its module by name (the library's own tests use `--stdlib-internals`) |
| `E_IMPORT_PATH_UNQUOTED` | a file or standard module path needs double quotes; the help line shows the import to write |
| `E_IMPORT_UNQUALIFIED_AMBIGUOUS` | two unaliased imports expose the same name, and the importing module does not declare it itself ([modules](language.md#modules-and-imports)). The editor has a fix for each of the two imports (`import "./b.ab" as b`, a choice: the name stays the other module's), and then, for each name of the aliased module written bare, a fix that writes `b.name` |
| `E_NAME_NOT_IMPORTED` | a [strict](language.md#strict-imports) module uses a name of a module it doesn't import; `help:` is the import to add (a warning under `--strict-imports=warn`) |
| `E_IMPORT_ALIAS_INVALID` | the import has an empty source or a spelling that can't be used as an alias |
| `E_IMPORT_ALIAS_DUPLICATE` | two imports in the same module use the same alias |
| `E_IMPORT_ALIAS_DECLARATION_COLLISION` | the alias has the same name as a declaration in the importing module |
| `E_IMPORT_ALIAS_TARGET_DUPLICATE` | the same resolved module is imported more than once, even if one spelling uses an alias |
| `E_IMPORT_ALIAS_MEMBER_UNKNOWN` | the module named by the alias exports no declaration of that name |
| `E_IMPORT_ALIAS_USED_AS_VALUE` | an alias qualifies a declaration at compile time. It isn't a value that can be assigned, passed or returned. |
| `E_IMPORT_REMAP_MANIFEST` | a line of the root `abla.toml`'s `[imports]` isn't `"<module>" = "<module>"` ([import remaps](packages.md#import-remaps)) |
| `E_IMPORT_REMAP_INVALID` | a remapped module doesn't exist, maps to itself, is remapped twice, or its target is remapped too |
| `E_IMPORT_REMAP_MISMATCH` | the target doesn't declare everything the source declares publicly with the same signatures; a `note:` per declaration missing or different |
| `E_IMPORT_REMAP_NOT_ROOT` | a dependency's `abla.toml` (not the root's) has an `[imports]` table |
| `E_IMPORT_PROVIDER_*` | a source provider expression or its result is invalid ([packages.md](packages.md)) |
| `E_PACKAGE_DIGEST_CHECK` | the compiler could not verify a package. Check the reported file operation or Git command and its stderr ([packages.md](packages.md)) |
| `E_PACKAGE_MANIFEST` | an `abla.toml` or `abla.lock` outside the grammar the compiler reads (one-line values, no multi-line strings, a table or package once, the known keys at the top, UTF-8 only, no integer with a leading zero) |
| `E_PACKAGE_IMPORT_OUTSIDE` | a dependency's module imports a file outside its own copy; it may import its own files, other packages by name and the standard library. Reported by a build and by `package update` |
| `E_PACKAGE_TRUSTED_DENIED` | a dependency's compile-time code generates a module or function with trusted or extern code without a grant; the help gives the `[dependencyCompileCapabilities]` line to add to the root manifest |
| `E_COMPILE_AUTHORITY` | a module graph's compile-time authority belongs to one entry and another asked for it |
| `E_PACKAGE_*` | lockfile, fetch, cache, digest, cycle and capability errors of dependencies ([packages.md](packages.md)) |
| `E_NATIVE_LIBRARY_MANIFEST` | invalid `nativeLibraries` in `abla.toml` |

For a local module path, check the path relative to the file that imports it.

```abla error
import "missing/file.ab"
fun main {}
// error: E_IMPORT_NOT_FOUND
// error: help: check the path and spelling
```

Write `import "abla/io"` for the standard-library module.

```abla error
import abla/io
fun main {}
// error: E_IMPORT_PATH_UNQUOTED
// error: help: write
```

Aliasing an import does not expose private declarations. If `helpers.ab`
defines `private fun answer(): int = 42`, this call reports
`E_NAME_PRIVATE`. Use a public declaration in that module, or remove
`private` if you own that declaration and mean to expose it.

```abla fragment
import "helpers.ab" as helpers
fun main: int = helpers.answer()
```

The following examples import these two modules:

```abla file=diagnostics-left.ab
fun value(): int = 42
```

```abla file=diagnostics-right.ab
fun value(): int = 0
```

An alias is an identifier. Use a name such as `left` that does not start
with a digit and isn't a keyword.

```abla error
import "diagnostics-left.ab" as 9left
fun main {}
// error: E_IMPORT_ALIAS_INVALID
```

Use different aliases for different modules.

```abla error
import "diagnostics-left.ab" as dependency
import "diagnostics-right.ab" as dependency
fun main {}
// error: E_IMPORT_ALIAS_DUPLICATE
```

Choose an alias that isn't already declared locally.

```abla error
import "diagnostics-left.ab" as dependency
fun dependency(): int = 0
fun main: int = dependency()
// error: E_IMPORT_ALIAS_DECLARATION_COLLISION
```

Import a module once and use that import's spelling everywhere in the file.

```abla error
import "diagnostics-left.ab" as left
import "diagnostics-left.ab"
fun main: int = left.value()
// error: E_IMPORT_ALIAS_TARGET_DUPLICATE
```

Use a declaration the aliased module actually exposes, such as
`left.value()` here.

```abla error
import "diagnostics-left.ab" as left
fun main: int = left.missing()
// error: E_IMPORT_ALIAS_MEMBER_UNKNOWN
```

To store a value, call or reference a declaration on the module.

```abla error
import "diagnostics-left.ab" as left
fun main: int {
    val result = left
    0
}
// error: E_IMPORT_ALIAS_USED_AS_VALUE
```

## Unused declarations and imports

Warnings do not by themselves refuse a build. These categories are separate:

| Code | Control and scope |
|---|---|
| `W_DISCARDED_FILE_WRITE` | `writeText`, `appendText` and `writeTextAtomic` return false on failure. Check the boolean or a `FileWriteResult` before reporting success. Use `val _ignored = …` to discard the result deliberately. This default warning leaves the exit status unchanged. |
| `W_LOST_MAP_UPDATE` | Appending to `m.get(k) ?? []` or setting a key on a fresh fallback map loses the update on a miss. Store the fallback too: `(m.get(k) ?? m.set(k, [])).append(x)`. |
| `W_DISCARDED_ARRAY_COPY` | `sorted`, `sortedBy`, `filter` and `mapped` return new arrays. Bind the result or use `val _ignored = …` if only callback effects matter. This default warning leaves the exit status unchanged. |
| `W_LOOP_SHRINKS_ARRAY` | Removing elements from the array a `for` loop is walking can skip values or cause an out-of-bounds read. Use `filter` or walk the indices backwards. The warning checks direct calls on the iterated name and leaves the exit status unchanged. |
| `W_DISCARDED_TASK` | A statement drops a [task](concurrency.md#tasks) or a local `val` creates one and is never used. Use `await` to run it. An explicit `val _ignored = …` suppresses the warning. A bare task expression returning a `Result` gets only `W_DISCARDED_RESULT`. Neither warning changes the exit status. |
| `W_DISCARDED_RESULT` | A statement drops an [`abla/result` Result](stdlib/result.md) or a task that yields one. This includes a final call in a `void` body. Handle the result, propagate the failure with `?? return` in a function returning `Result`, or bind an intentional discard to `val _ignored`. Use `await` to run a task. An unused local of type `Thread<Result<T>>` also warns unless its name starts with `_`. Check the worker with `when (await worker)`. This default warning leaves exit status unchanged. |
| `W_FRESH_IDENTITY` | Batch builds warn when `==` or `!=` compares an object or array created in the comparison itself. A constructor, automatic `copy()` or array literal gives a new identity, so `p == p.copy()` is always false. Compare the fields or elements you care about. The warning leaves the exit status unchanged. |
| `W_DISCARDED_COMPARISON` | Batch builds warn when a statement compares two values and discards the result. A comparison that contains a call or assignment, or ends a block, is exempt except for a discarded `atomic` ending in a comparison written with `<-` followed by a space. `slot <- 42` means `slot < -42`. Use `=` for assignment or use the comparison as a condition. |
| `W_MANIFEST_SPELLING` | A setting or table in the project’s own `abla.toml` looks like a misspelling of an absent one. Unknown settings stay legal. |
| `W_UNUSED_IMPORT` | On for batch builds by default; `--no-warn-unused-imports` or `ABLA_WARN_UNUSED_IMPORTS=0` disables it, `--warn-unused-imports` enables it over the environment; cached builds replay their saved import warnings |
| `W_UNUSED_LOCAL` | Opt in with `--warn-unused-locals`; an unused local binding in the project's own checked code |
| `W_UNUSED_PARAMETER` | Opt in with `--warn-unused-parameters`; an unused parameter, with exported/native/protocol cases excluded |
| `W_REDUNDANT_CONVERSION` | Opt in with `--warn-redundant-conversions`; a conversion that does nothing: `int(x)` of an `int`, or `int(x)` of a narrower integer where an `int` is taken as it is (an argument of a function with no overload, a constructor's, a declared local's initializer); the editor's `redundantConversions` setting gives it a fix that removes the conversion |
| `W_POSITIONAL_CONSTRUCTOR` | Editor hint (with the idiom hints): a call of a class's constructor that passes ten or more arguments by position, none of them named, where the class and its parameter names are known. The fix, of kind `rewrite`, inserts `parameter = ` before each argument and changes nothing else: the arguments, their order and the text between them stay as written. A call with a comment before an argument, a lambda argument, a generic class, a call through an alias or an argument whose syntax tree begins after its own parenthesis gets no hint |
| `W_COPY_CALL` | Editor hint (with the idiom hints): a call of a non-generic class's constructor that takes all its fields but one or two, in order, from one value (`Paint(p.op, p.x, p.y - d, p.w, p.h, p.radius)`) and gives the others as plain reads (no call, assignment or lambda). The fix, of kind `rewrite`, writes `p.copy(y = p.y - d)`. A class with a resource field, a call with a comment, or one that changes three fields gets no hint |
| `W_TRUSTED_UNUSED` | Opt-in build warning (`--warn-unused-trusted`) or editor hint (initialize `unusedTrusted`). Reports a `trusted fun` or method whose checked body and parameter defaults use nothing that needs trust. An ordinary call to another `trusted fun` needs no trust of its own. The editor offers to remove the modifier, and `ablac fix --only W_TRUSTED_UNUSED` applies that fix after validation. |
| `W_UNUSED_DECLARATION` | Opt in with `--warn-unused-declarations`; unused declarations/members/fields, subject to conservative references and exemptions |

The opt-in checks bypass the native build cache. Leading `_` marks deliberately
unused names. Editor graph clients request their own categories in initialize;
see [the toolchain warning controls](toolchain.md). These are conservative
source-use checks, not a proof that every unreachable declaration is reported.
`@exportLocal` binding/signature failures remain errors, as described above;
they are not unused-declaration warnings.

For example, the compiler reports `W_UNUSED_IMPORT` for a helper imported by
`main.ab` when nothing in the program uses its declarations. Remove the import,
or use `export import` when a package entry is meant to pass that module on.

## Editor idiom hints

These hints appear in checked workspace files in graph analysis. Hints with
edits leave comments and code with uncertain types or effects alone.

| Code | Meaning |
|---|---|
| `W_NULLABLE_EARLY_EXIT` | Combine an inferred nullable scalar binding and the immediately following null guard with `?? return` or `?? continue`. A nullable object binding also qualifies when its only later use is the block’s final field read. The null branch must only exit, with at most a literal return value. The initializer still runs once. |
| `W_GUARDED_LAST` | Use `last() ?? fallback` for `if (xs.size > 0) xs[xs.size - 1] else fallback` when `xs` resolves to the same array of non-null elements throughout and the fallback is a literal. Also combine a nonempty check and a guarded local update that compares with the tail and assigns that same tail. |
| `W_REDUNDANT_INTERFACE_OVERRIDE` | Remove a standalone method identical to its resolved interface default in the same file. The methods must have matching parameter types and modes, names and written result types, with a constant or empty body. Ambiguous defaults, competing extensions, comments and annotations keep the override. |
| `W_MAP_ENTRIES` | Suggest iterating over `entries()` from `abla/map` when a loop over `keys()` begins by looking up the current key in the same map. It allocates a snapshot, so the suggestion carries no edit. |
| `W_ARRAY_REMOVE_LAST` | With `abla/array` imported, combine a last-element read and the adjacent truncation to size minus one. The pair must start a branch guarded by a nonempty check on the same array of copied scalars. |
| `W_FILLED_ARRAY` | Use `filledArray(count, value)` for a local initializer, typed global initializer or typed constructor field default with four or more identical scalar literals when the helper infers the same element type. Nullable values, mixed literals and comments keep the original array. |
| `W_INTEGER_CLAMP` | With `abla/math` imported, replace `if (v < low) low else if (v > high) high else v` with `clamp(v, low, high)` for an immutable `int` binding and ordered signed decimal literal bounds. Kernel code keeps the conditional. |
| `W_HEX_ENCODE` | With `abla/crypto` imported, replace a complete lowercase hex loop over the bytes of a string parameter with `hexEncode`. Both digits and their order must match, and the loop may only update the result. |
| `W_ARRAY_MAPPED` | Replace a fresh array and the immediately following single-append loop with [`array.mapped`](stdlib/arrays.md). The hint covers simple scalar transforms with no calls or captures when the standard extension is already imported and resolves unambiguously. |
| `W_LOGICAL_ASSIGNMENT` | Replace `x = x && expr` or `x = x \|\| expr` with the corresponding Boolean assignment for an ordinary mutable local. |
| `W_COMPOUND_ASSIGNMENT` | Replace `x = x + expr` (or `-`, `*`, `/`, `%`) with `x += expr` for an ordinary mutable local. The two spellings parse to the same tree. A left operand that is itself an operation (`x = x - a - b`), a parenthesized read and a comment inside the update are left alone. |
| `W_INDEX_LOOP` | Replace `for (i in 0 until xs.size) { val x = xs[i] … }` with `for (x in xs) { … }` when the index has no other use. `xs` must be a parameter or a single `val` that nothing reassigns, holding a string or an array of plain scalars. Both loops read the size once and each element when its iteration starts. |
| `W_REDUNDANT_RETURN` | Remove a bare `return` that ends a function body and changes nothing: after a call, an assignment or a local in a function declared `: void`, or after a loop in that or in a function with no result type. A `return` after a call, an assignment or a local in a function with no result type keeps it `void` and is left alone, as is an early `return` and one with a comment before it. |
| `W_BYTE_NUMBER` | Write a number from 32 to 126 compared with a byte of a string or an `array<u8>` (`text[i] == 47`) as the character literal it is (`text[i] == '/'`), the same integer constant. Only a decimal number, and only a byte read by indexing a name or a chain of field names. |
| `W_SIZE_COMPARISON` | Replace `x.size == 0` with `x.isEmpty()`, and `x.size != 0` or `x.size > 0` (also with the zero first) with `x.isNotEmpty()`, when `x` is an array, a string or a map named by a name or a chain of field names. A call or an index in `x`, a bound other than zero and a comment inside the comparison are left alone, as is every one when the program declares its own `isEmpty` or `isNotEmpty` extension. |
| `W_WHEN_LADDER` | Rewrite a chain of three or more tests of the same name or field chain against distinct string, integer or character literals as `when`. A rung joined with `\|\|` becomes a comma-separated arm. A standalone line comment between rungs moves above its arm with its text preserved. Inline and block comments, repeated literals, mixed subjects, nullable subjects, calls, and literals on the left are left alone. A chain with no final `else` gets `else -> {}`. |
| `W_REDUNDANT_ANNOTATION` | Opt-in editor hint via `redundantAnnotations`. Remove an empty local array or map's annotation when its first use is a direct `append` or `set` in the same block and the arguments independently have the exact types in the annotation. Earlier reads, conditional first uses, context-dependent types and comments keep the annotation. Use `ablac fix --only W_REDUNDANT_ANNOTATION` to apply it from the command line. |
| `W_REDUNDANT_THIS` | Editor hint, opt-in (initialize `redundantThis`; `ablac fix` applies it only with `--only W_REDUNDANT_THIS`, as it flags every such line): a field written `this.x` in a method of a class or in an extension function of one, read or assigned, where `x` alone names the same field. A field's bare name beats a top-level name in a method, so what keeps the `this.` is a parameter, local, lambda parameter, loop variable or named argument called `x` anywhere in that method (the whole method is left alone for `x`), a generic class, and a call (`this.f()`), which the hint does not touch. The fix, of kind `rewrite`, removes `this.`. |

## Builds

| Code | Meaning |
|---|---|
| `E_BUILD_TARGET_*`, `E_BUILD_ARTIFACT_UNSUPPORTED` | an unknown target, artifact or target definition ([programmable-builds.md](programmable-builds.md)) |
| `E_TARGET_HOST_LINK` | a hosted Linux executable or shared library built on macOS, which has no Linux sysroot to link against |
| `E_BUILD_GRAPH_*`, `E_BUILD_PROGRAM_REQUEST`, `E_BUILD_OUTPUT`, `E_BUILD_IO` | a programmable build graph that is invalid or couldn't be published |
| `E_BUILD_WASM_NO_EXPORT` | a Wasm module has no callable export or start function. Add `@export("name")` to a top-level function ([browser example](tour/12-targets.md#call-abla-from-a-browser-button)) |
| `E_BUILD_CONCURRENT` | another build of the same output replaced the object a macOS build with debug information was linking ([programmable-builds.md](programmable-builds.md)): build again |
| `E_SOURCE_NOT_FOUND` (a build call's program) | a program a build file requests whose entry is not there ([programmable-builds.md](programmable-builds.md)) |
| `E_BUILD_PATH_OUTSIDE` | a path compile-time code names (a build call's entry or output, a file operation) outside its source file's project (the nearest `abla.toml` with a `name`, else the repository root, else the working directory) ([programmable-builds.md](programmable-builds.md), [compile-time.md](compile-time.md#paths-at-compile-time)) |
| `E_ARTIFACT_*` | artifact roots and slices ([programmable-builds.md](programmable-builds.md)) |
| `E_NATIVE_TOOLCHAIN` | the linker or another native tool failed |

## Internal errors

`E_IR_*`, `E_LLVM_*`, `E_COMPILER_UNCLASSIFIED` and `E_INTERNAL` come from
the later compiler stages. Every source mistake should be reported by an
earlier check, with its own code. So if you see one of these, it is a
compiler bug, whether or not another error came before it. Please report it
with the smallest program that shows it.

