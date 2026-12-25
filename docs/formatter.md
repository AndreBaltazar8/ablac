# Formatting Abla source

`ablac fmt file.ab` formats a file in place. Give several files or directories
to format them in stable path order. Directory traversal selects `.ab` files,
skips hidden directories, and does not follow symbolic links. A `build`
directory is treated as generated output unless it contains a module `entry.ab`
or is an explicit operand; this keeps modules such as `abla/build` included.
Recursive formatting and `--check` skip copies in `vendor/<package>` marked
with both `.abla-revision` and `.abla-digest`. Other sources in `vendor` are
formatted normally. An explicit `ablac fmt vendor/x` can change the copy
and invalidate its locked digest.
An explicit symbolic-link operand is rejected rather than replacing the link.

```sh
ablac fmt src/ stdlib/
ablac fmt --check src/ stdlib/
ablac fmt - < input.ab > formatted.ab
```

`--check` never writes. It prints a unified diff and exits 1 when formatting is
needed, 0 when every input is clean, or 2 on invalid input, a preservation-check
failure, an unknown option or an I/O error. `-` reads stdin and writes formatted
source to stdout; it cannot be combined with file operands. With `--check -`,
stdout contains the diff instead. Diffs use one enclosing prefix/suffix hunk
per changed file; they are deterministic and valid unified diffs, but need not
be minimal when changes are far apart. Paths with whitespace, control
characters, quotes or backslashes use Git-style C quoting in diff headers.

## Style

The style follows the compiler and standard library: four spaces per block,
spaces around binary operators and after commas/type colons, no spaces inside
parentheses or brackets, same-line opening braces, and compact guards and
expression-bodied functions. Existing punctuation and literal spellings stay:
the formatter does not add braces, remove semicolons, change numeric bases,
reorder imports or rewrite calls. Parser-ambiguous type/operator adjacency is
kept rather than interpreted by another grammar.

Intentional line breaks and aligned continuations remain. Blank-line runs are
collapsed to one empty line; trailing whitespace is removed outside verbatim
regions. Line endings outside those regions become LF, with a final newline
for nonempty files.

## Line width

`--width` accepts 40–240 UTF-8 byte columns, default 100. Existing line breaks
remain; the formatter does not flatten intentional vertical groups. On an
over-width line it selects the last eligible boundary within the width, in
this priority order:

1. After a parameter, call-argument or array-element comma.
2. After a value assignment or an actual binary operator.
3. Before a member-chain dot.

Parameter separators come directly from the compiler parser; type-argument
commas are not mistaken for argument separators. The other boundaries come
from parsed expression spans. Comments and verbatim regions cannot be split
or have their attachment changed. Newly broken continuations use four spaces
relative to their surrounding group; existing deeper alignment remains.

If no boundary fits, the first eligible boundary isolates the following code.
An indivisible literal, comment, identifier, type or already-deep indentation
may still exceed the soft width. With no eligible boundary, the line stays
whole. Layout is normalized to an exact fixed point, with a bounded failure
instead of writing if it does not converge. The ordinary round-trip and
second-pass checks remain mandatory.

## Preservation checks

Formatting uses the compiler's own lexer and parser. Before writing, it requires
unchanged significant tokens, full parsed syntax equality modulo positions,
unchanged comment bytes and attachment, and a byte-identical second formatting
pass. A failure leaves the original file untouched. All inputs are validated
before the first write; each changed file is published atomically with its
existing permission mode. An I/O failure midway through publication is not a
transaction across all files.

Trailing comments stay trailing, documentation comments stay before the same
syntax, and inline/dangling comments retain their token boundary. Their text
is never wrapped or rewritten, including spaces inside block comments.

Strings and interpolation bodies, raw text blocks, custom subparser invocations
and declaration-block source payloads stay verbatim. An invocation written `$name <tag ...>text</tag>` is kept to the end of its tags (its text may hold `;`, `,` and `&amp;`, and span lines); one whose
body its provider bounds by its own quoting (a `$sql {...}` or a raw block with backticks) cannot be bounded without running the provider, and the file is refused. Raw-string indentation is
part of the literal and is preserved. The formatter neither loads imports nor
executes compile-time code or subparser providers. If the preliminary parser
cannot safely parse/bound a construct, the command refuses that input rather
than guessing. Syntax errors are reported; type checking is not required.
