# Indexed analysis and positional queries

This extends [graph-v1](analysis-graph.md), without changing default protocol-1
requests or snapshot bytes.
Clients opt in with `analysisMode: "graph-v1"` and check `analysis-queries-v1`.
The [fields projection](analysis-fields.md) lets background refreshes omit
occurrences from the reply while retaining the complete internal query index.

## Completion before the next analysis

With `analysisMode: "graph-v2"` and the `analysis-member-edit-v1` capability,
a client can ask for `query/members` immediately after `document/change`.
Send the last analyzed `revision`, the file `uri`, the new document version
as `pendingVersion` and the UTF-8 byte `offset` just after the dot in the
new text. Keep the usual background analysis scheduled for diagnostics.

The service can reuse the typed receiver after a single edit that inserts a
dot or removes a member name, optionally with empty parentheses. The rest of
the source and the graph inputs must still match. The reply has the normal
member shape. On `null` or `stale_revision`, analyze and query again. Discard
answers overtaken by another edit. The query leaves the held revision alone.
Without `pendingVersion`, the usual current-revision check still applies.

## Ownership on save

In either graph mode, set `ownershipOnSave: true` in `initialize` and check for
`analysis-ownership-v1`. This retains lowering inputs for the current fully
typed primary graph. After publishing the semantic reply, a client can send
`query/ownership` for the saved open document. Pass its `uri`, integer
`version` and the analysis `revision` string.

The reply echoes those three fields and sets `phase` to `"ownership"`.
With `checked: true`, `diagnostics` holds the saved file's located
`E_OWNERSHIP`, `E_BORROW_CONFLICT` and `E_DEFINITE_ASSIGNMENT` findings,
including byte ranges, related locations and help. The check covers ordinary
functions and methods, including nested closures and uncalled functions.
Global initializers are outside its scope. The optional integer `skipped`
counts omitted bodies, including compile-time functions, bodies needing
expansion and generic templates without an instance. A newer request can
interrupt the check between bodies. In that case expect `checked: false`,
`cancelled: true` and no diagnostics.

If typed input is unavailable, including after an incremental replay, expect
`checked: false`, `message: "ownership not checked yet"` and no diagnostics
field. The query never forces full typing. The semantic snapshot's `complete`
flag is independent of this check.

Discard a `stale_revision` error or a reply overtaken by an edit. Keep the
ownership findings separate from semantic diagnostics and replace them on
each save. Publish both lists together and clear the ownership list on edits,
dependency changes, close or service restart.

## Queries

The JSON-lines schema-1 envelope is unchanged. New methods:

| Method | Result `value` |
| --- | --- |
| `query/definition` | The declaration's existing symbol record, or null |
| `query/hover` | `{range, type, symbol}` at an identifier, or null; on the keyword of a `trusted("reason") { }` block `{range, type: null, symbol: null, trustedReason}` |
| `query/references` | `{uri, range}` locations, including the declaration |
| `query/supertypes` | Symbol records of a class's or interface's direct supertypes |
| `query/subtypes` | Symbol records of the classes and interfaces directly below one |
| `query/implementations` | For a class or interface, every type below it; for a member, the members of its name in those types and their extension functions |

The three hierarchy queries (capability `analysis-hierarchy-v1`) answer from names
the compiler resolved, never from a match of spellings: a class's or interface's
`: I, J` by the declarations its header's names resolve to (across modules and
import aliases, as the occurrences name them), an `extend T : I` by the
whole program's declarations after the front end (where module prefixes make each
type's name unique), and each type's extension functions by the type their
receiver names. A type argument or a parameter's type is not a supertype. Only symbols of the analysed
documents are returned (a supertype in the standard library is left out). The
relationships are those of the full analysis behind the answer: an edit that
replays only a body keeps them, as no header changed.

Parameters are a local absolute file `uri`, a nonnegative integer UTF-8 byte
`offset`, and optionally the last observed `revision` string. Ranges are half
open. An offset in whitespace, a comment or at end-of-file has no identifier.
A hover's type may be empty when sema did not export a type at that token; its
symbol detail retains the compiler's declaration description. Unknown targets
return null or an empty reference array, never a guessed cross-file name match.

```json
{"schema":1,"id":2,"method":"query/definition","params":{"uri":"file:///project/main.ab","offset":85,"revision":"1"}}
```

The result is `{revision, complete, pending, value}`. The same pre-CT limitations
as graph-v1 apply: a known target can be queried while `complete` is false.
`stale_revision` rejects a supplied revision after source or configuration changes;
`document_not_analyzed` rejects a file outside the selected program graph.
Offsets outside the file and invalid URI/number forms use `invalid_params`.
Legacy mode rejected these methods with `method_not_found` (history: it was removed in #832).

## Indexing and invalidation

Reference export previously scanned every declaration, resolved name and typed
call for every identifier. It now builds one semantic-group index of resolved
name spans, per-source calls and declaration handles. Declaration selections use
an exact span map; call spans use a binary search into the source tokens, visiting
only tokens within each call. The original precedence and first-success ordering
remain unchanged. This optimization also serves legacy schema-1 export.

Graph mode retains one immutable exported snapshot plus indexes by document path,
declaration ID and reference target. A positional query binary-searches the
selected document's occurrences. It does not encode or transmit a full snapshot.
There is no edit history or retained semantic AST in this cache.

Every request still loads and validates the module graph. Before reusing a
snapshot it compares exact source, manifest and lock contents and graph diagnostics,
and checks the overlay revision. This deliberately avoids stat-only validation.
An unchanged request reuses the exported snapshot; an edit rebuilds sema and
replaces the current generation. Changing the entry resets module state. This
is bounded snapshot reuse, not incremental function-level type inference.

`tools/test-analysis-graph.sh` covers positional UTF-8 offsets, cross-file
references/definition/type queries, empty and invalid positions, stale revisions,
overlay changes/close, disk changes, incomplete CT and legacy method rejection.

## Measurement

Three alternating rounds on CPU 6, fresh cache per process, same frozen abla-one
entry graph as [the graph baseline](analysis-graph.md). The comparison is the
`77673baa` stage-3 compiler against the indexed compiler. Host load reached about
37; all samples, including a 9.76 s baseline outlier, are retained in
[analysis-query-measurements.json](analysis-query-measurements.json).

| Request | Graph baseline median (range), seconds | Indexed median (range), seconds |
| --- | --- | --- |
| Cold | 4.438 (4.392–9.763) | 2.294 (2.144–2.591) |
| Unchanged snapshot | 5.107 (4.953–6.290) | 0.284 (0.278–0.333) |
| Prepended-comment edit | 4.707 (4.519–6.128) | 2.515 (2.412–3.254) |

All nine paired snapshot replies are byte-identical: 26 modules, zero diagnostics,
three pending CT sites, 9,142,474 bytes before the comment edit. For a typed
identifier in a reached project module, warm definition/hover/reference queries
had medians 0.155 / 0.094 / 0.152 s and replies 1,293 / 1,349 / 1,332 bytes. These
include graph/input validation; they do not claim incremental semantic analysis.

## Validation

Based on `1db99b32`, including its launcher-path correction. The baseline compiler
is byte-identical to the lead's frozen ag stage 2. The new graph/query and legacy
analysis-service scripts pass through **build/ablac**, the symlinked limited
launcher used by the suite. The frontend-analysis target also passes.

Full default-protocol replies for abla-one plus a UTF-8 overlay are byte-identical
to frozen master. Fib, nbody and JSON readers retain exact LLVM IR and executable
bytes. Two self-builds produce byte-identical stage 2 and stage 3 executables
(SHA-256 `0fbe77aaa3a6b29c7a96ebe6bb3677c74b607ee4a51444b4edcab18ab6a252b6`).
The full suite remains the lead's gate; no abla-lsp repository edits or public
protocol-client release are included.
