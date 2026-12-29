#!/usr/bin/env bash
# `trusted("reason") { … }` (decision #247): a block of an ordinary function that may do what only trusted code may.
# Checked here (the run-time, compile-time and generic behaviour of a block is tests/cases/modules/trusted-block.ab, in the parity rows):
#   - tests/cases/trusted-block/accepted.ab builds and runs: a block is an expression, blocks nest, a lambda made in a block that
#     has a block of its own is accepted, and a trusted function's lambda is trusted as before;
#   - the same call beside the block, in the same function, is `native.trust` (one error: only the block is trusted), and so
#     is a trusted field written beside it;
#   - a lambda made inside a block is not trusted (`native.trust`, one error);
#   - a block without its reason, with an empty or a templated one, and a reason without a block are parse errors;
#   - narrowed-before.ab and narrowed-after.ab (a trusted function of abla-postgres's shape, and the same with blocks around its two
#     trusted lines) print the same; the seeded mistake of seeded-before.ab (a stray reset of the descriptor) builds, and the same
#     line in seeded-after.ab, beside the blocks, is refused;
#   - `ablac doc` lists the blocks of a function with the line and reason of each, and the editor's hover on the keyword
#     gives the reason (tests/analysis-graph/session.mjs, trusted_hover);
#   - with --warn-unused-trusted a block that uses nothing needing trust is named (W_TRUSTED_UNUSED), a block that does is
#     not, and a trusted function whose only trusted use is in a block of its own is named too, and one whose block holds a
#     lambda that uses the function's trust is not (the lambda is credited to the function, never to the block).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/trusted-block
rm -rf "$out"
mkdir -p "$out"
cases=tests/cases/trusted-block
fail() { echo "trusted block: $1" >&2; exit 1; }
build() { # name [flags]: the log in $out/<name>.log, the status in $status
    local name=$1
    shift
    status=0
    "$compiler" --diagnostic-format=legacy build "$cases/$name.ab" -o "$out/$name" --fast --no-cache "$@" > "$out/$name.log" 2>&1 || status=$?
}
errors() { sed -nE '/^error/{s/^error\[([A-Z_]+)\]: /\1 /;s/@[0-9]+$//;p;}' "$out/$1.log" | sort; }

build accepted
[[ $status == 0 ]] || fail "accepted did not build: $(head -4 "$out/accepted.log")"
! grep -q '^warning' "$out/accepted.log" || fail "accepted warned: $(grep -m2 '^warning' "$out/accepted.log")"
[[ $("$out/accepted") == "true 11 true true" ]] || fail "accepted printed: $("$out/accepted")"

refused() { # name, the errors it must give (one per line, sorted)
    build "$1"
    [[ $status != 0 ]] || fail "$1 built"
    [[ ! -e "$out/$1" ]] || fail "$1 was refused but wrote its output"
    [[ $(errors "$1") == "$2" ]] || fail "$1: the errors differ: $(diff <(echo "$2") <(errors "$1") | head -6)"
}
refused outside 'E_SEMANTIC native.trust:nativePointerAddress'
refused lambda 'E_SEMANTIC native.trust:nativePointerAddress'
refused field 'E_SEMANTIC native.trust:NativeByteBuffer.closed'
refused bare 'E_PARSE_TRUSTED_REASON a `trusted` block needs its reason'
refused empty-reason 'E_PARSE_TRUSTED_REASON the reason of a `trusted` block is a string literal, not empty and without `${}`'
refused template-reason 'E_PARSE_TRUSTED_REASON the reason of a `trusted` block is a string literal, not empty and without `${}`'
# (A reason and no block: the missing block, and the statement that follows it, are both reported.)
build no-body
[[ $status != 0 ]] && grep -q 'E_PARSE_TRUSTED_BODY' "$out/no-body.log" || fail "no-body: $(head -4 "$out/no-body.log")"

# A real function narrowed (the shape of abla-postgres's PgPureTls.upgrade: trusted for two lines that reset a descriptor
# number): whole and narrowed print the same, and a mistake seeded into the part nobody audited as trusted (a stray reset of the
# descriptor number) is accepted by the trusted function and refused beside the blocks.
for name in narrowed-before narrowed-after seeded-before; do
    build "$name"
    [[ $status == 0 ]] || fail "$name did not build: $(head -4 "$out/$name.log")"
    [[ $("$out/$name") == "78 3 -1" ]] || fail "$name printed: $("$out/$name")"
done
refused seeded-after 'E_SEMANTIC native.trust:TcpConnection.descriptor'

build unused --warn-unused-trusted
[[ $status == 0 ]] || fail "unused did not build: $(head -4 "$out/unused.log")"
count=$(grep -c 'warning\[W_TRUSTED_UNUSED\]' "$out/unused.log" || true)
[[ $count == 4 ]] || fail "unused: $count warnings, not 4: $(grep W_TRUSTED_UNUSED "$out/unused.log")"
! grep -q '`leaky` is `trusted`' "$out/unused.log" || fail "unused: leaky is named but its lambda uses the function's trust"
[[ $(grep -c 'block uses nothing that needs trust' "$out/unused.log") == 3 ]] || fail "unused: the plain block and both of leaky's blocks must be named"
grep -q 'this `trusted("…") { }` block uses nothing that needs trust' "$out/unused.log" || fail "unused: the plain block is not named"
grep -q '`wrapper` is `trusted` but uses nothing that needs trust' "$out/unused.log" || fail "unused: wrapper is not named"
[[ $("$out/unused") == "42 true true true" ]] || fail "unused printed: $("$out/unused")"
# `ablac doc` lists a function's blocks with their reasons and the line of each (a copy of the standard library's shape: abla/<module>/entry.ab).
mkdir -p "$out/doc-root/abla/probe"
cat > "$out/doc-root/abla/probe/entry.ab" <<'EOT'
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"

/** The first byte's address is known. */
fun addressKnown(buffer: NativeByteBuffer): bool {
    val known = trusted("the buffer is open: this is the address it was made with") { nativePointerAddress(buffer.address) != 0 }
    known
}

/** No block here. */
fun plainValue(): int = 42
EOT
"$compiler" doc --stdlib "$out/doc-root" --output "$out/doc-out" > "$out/doc.log" 2>&1 || fail "doc failed: $(head -4 "$out/doc.log")"
page=$out/doc-out/probe.md
[[ -f $page ]] || page=$(find "$out/doc-out" -name 'probe*.md' -print -quit)
grep -q -- '- line 6: the buffer is open: this is the address it was made with' "$page" || fail "doc: the block and its reason are not listed: $(grep -n -i 'trusted' "$page" | head -3)"
[[ $(grep -c 'Trusted blocks' "$page") == 1 ]] || fail "doc: a function without a block has a listing"

# Hover on the keyword gives the reason (the analysis service's query/hover).
ANALYSIS_TEST_FILTER=trusted_hover ABLA_SYSROOT="$root" ABLA_COMPILE_EVAL=jit node tests/analysis-graph/session.mjs "$compiler" > "$out/hover.log" 2>&1 || fail "hover: $(tail -4 "$out/hover.log")"

echo "trusted block: accepted, 6 refusals and a parse error, and the unused-trust warnings checked"
