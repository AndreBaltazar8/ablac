#!/usr/bin/env bash
# Const parameters (src/const_params.ab, docs/language.md#const-parameters):
#   - two call sites with different const arguments give two copies, named by the stable scheme
#     (`scale__abla_const_3_false`, `m` before a negative argument), each with the branches its constants decide folded
#     away before lowering (no conditional branch left in its IR), and the program computes what it should;
#   - a const parameter passed on, and recursion passing the same const argument, reuse copies (and terminate);
#   - tests with `!`, `||`, `!=`, `<=`, `>=` and a bool `==` fold; `&&` and `||` fold from their left side only, so a
#     call on the left of a constant still runs (and stays in the IR);
#   - a default naming a const parameter takes its value in each copy, and an `@export` or `@exportChecked` function's
#     copies aren't exported (two would clash);
#   - a function's own parameter or local named like a template (`scale`, a lambda `pick`) is its own, not the template,
#     and only in its scope: after a block's `val scale`, `scale(5, …)` calls the copy;
#   - a `@kernel` copy is a kernel of its own under its copy name, and a plain kernel calling it is one too, and both
#     compute what they should on the CPU backend; the copies keep the template's @launchBounds (the template, no
#     kernel, drops it);
#   - two modules' private templates of one name get copies of their own;
#   - each misuse is refused with its code: a non-const argument (const.argument), one past a local's scope
#     (const.argument), recursion that changes a const argument (const.argument), a literal of the other type
#     (const.argument-type), the function as a value (const.function-value), a type other than int or bool
#     (const.type), a default (const.default), a method (const.site), a shadowed const parameter (const.shadowed), an
#     overloaded name (const.overloaded), a declaration named with the copies' infix (const.reserved), more copies than
#     the limit (const.copies); a call with too few arguments is reported as any call is, on the copy
#     it names (function.arity:twice__abla_const_2).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cases=$root/tests/cases/const-params
out=$root/build/const-params
rm -rf "$out"
mkdir -p "$out"
fail() { echo "const params: $1" >&2; exit 1; }

"$compiler" build "$cases/main.ab" -o "$out/main" --no-cache > "$out/main.log" 2>&1 ||
    fail "main.ab did not build: $(head -5 "$out/main.log")"
ABLA_MAX_SECONDS=60 "$root/tools/run-limited.sh" "$out/main" > "$out/main.out" 2>&1 || fail "main exited $?: $(cat "$out/main.out")"
expected=$'-1\n1\n0\n15\n-15\n-8\none\ntwo\nother\n5\n8\n42\n3 1 1\nleft\nleft\n0 1\n40 20\n6 15 5 8\n3\n10'
[[ $(cat "$out/main.out") == "$expected" ]] || fail "main printed: $(tr '\n' ' ' < "$out/main.out")"

# The IR of a --fast --debug build (kept as text beside it): its functions keep their names and its pipeline leaves a
# branch on a constant that the pass did not fold, where --emit-llvm's optimized IR (and a build without debug
# information, ABLA_DEBUG=0 in the suite) would hide it.
ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$cases/main.ab" -o "$out/main-ir" --fast --debug --no-cache > "$out/emit.log" 2>&1 ||
    fail "the --fast build with its IR kept failed: $(head -5 "$out/emit.log")"
cp "$out/main-ir.ll" "$out/main.ll"
# The body of the function named $1 in the IR (main.ab's functions are `main.<name>`).
body() { awk -v name="main.$1" '/^define / && index($0, "@" name "(") { on = 1 } on { print } on && /^}/ { exit }' "$out/main.ll"; }
for copy in scale__abla_const_3_false scale__abla_const_3_true scale__abla_const_m2_false scale__abla_const_4_false \
    pick__abla_const_1 pick__abla_const_2 pick__abla_const_7 relay__abla_const_4 countdown__abla_const_2 \
    sign__abla_const_m9223372036854775808 sign__abla_const_9223372036854775807 sign__abla_const_0 \
    logic__abla_const_true_2 logic__abla_const_false_2 logic__abla_const_true_5 both__abla_const_false \
    either__abla_const_true withDefault__abla_const_4 exported__abla_const_2 exported__abla_const_5 checked__abla_const_2 checked__abla_const_5 \
    scale__abla_const_5_false; do
    [[ -n $(body "$copy") ]] || fail "no function $copy in the IR"
done
# Folded: a copy whose every `if` its constants decide has no conditional branch.
for copy in scale__abla_const_3_false scale__abla_const_3_true pick__abla_const_1 pick__abla_const_2 pick__abla_const_7 \
    sign__abla_const_m9223372036854775808 sign__abla_const_0 logic__abla_const_true_2 logic__abla_const_false_2 \
    logic__abla_const_true_5; do
    if body "$copy" | grep -E '^\s*br i1 ' >/dev/null; then fail "$copy still branches: $(body "$copy" | grep -cE '^\s*br i1 ') conditional branches"; fi
done
# countdown's own test (n <= 0) is not a constant's: it stays.
body countdown__abla_const_2 | grep -E '^\s*br i1 ' >/dev/null || fail "countdown__abla_const_2 lost its runtime branch"
# The left side of `loud() && false` and `loud() || true` runs.
for copy in both__abla_const_false either__abla_const_true; do
    body "$copy" | grep -F '@main.loud(' >/dev/null || fail "$copy doesn't call loud: its left side was folded away"
done

"$compiler" build "$cases/kernel.ab" -o "$out/kernel" --fast --no-cache > "$out/kernel.log" 2>&1 ||
    fail "kernel.ab did not build: $(head -5 "$out/kernel.log")"
ABLA_MAX_SECONDS=60 "$root/tools/run-limited.sh" "$out/kernel" > "$out/kernel.out" 2>&1 || fail "kernel exited $?: $(cat "$out/kernel.out")"
grep -E '\.entry scaleBy__abla_const_3\b' "$out/kernel.out" >/dev/null || fail "no PTX entry scaleBy__abla_const_3: $(cat "$out/kernel.out")"
grep -E '\.entry scaleBy3\b' "$out/kernel.out" >/dev/null || fail "no PTX entry scaleBy3: $(cat "$out/kernel.out")"
if grep -E '\.entry scaleBy\b' "$out/kernel.out" >/dev/null; then fail "the template scaleBy is a kernel: $(cat "$out/kernel.out")"; fi
grep -Fx 'cpu: 3 6 9 12 5 10 15 20' "$out/kernel.out" >/dev/null || fail "the kernels on the CPU: $(tail -1 "$out/kernel.out")"
# The template's @launchBounds(64) is each copy's (the copies for 3 and 5), and not the plain scaleBy3's.
[[ $(grep -cE '\.maxntid 64\b' "$out/kernel.out") == 2 ]] || fail "not two .maxntid 64 (one per copy): $(cat "$out/kernel.out")"

# Two modules' private templates of one name, each with its own copies.
"$compiler" build "$cases/modules/main.ab" -o "$out/modules" --fast --no-cache > "$out/modules.log" 2>&1 ||
    fail "modules/main.ab did not build: $(head -5 "$out/modules.log")"
[[ $(ABLA_MAX_SECONDS=60 "$root/tools/run-limited.sh" "$out/modules" 2>&1) == '10 102' ]] ||
    fail "modules printed: $(ABLA_MAX_SECONDS=60 "$root/tools/run-limited.sh" "$out/modules" 2>&1)"

# Each refusal: the file, its code and detail (an extended regex), with the argument's position where there is one.
for refused in non-const:const.argument:twice:1 scope:const.argument:twice:1 recursion:const.argument:down:1 \
    argument-type:const.argument-type:show:1:i64 function-value:const.function-value:twice type:const.type:greet \
    default:const.default:twice method:const.site:times shadowed:const.shadowed:twice overloaded:const.overloaded:twice \
    reserved:const.reserved:twice__abla_const_2 'copies:const.copies:l[0-9]+:1024' too-few:function.arity:twice__abla_const_2; do
    IFS=: read -r name code detail position <<< "$refused"
    status=0
    "$compiler" build "$cases/errors/$name.ab" -o "$out/$name" --fast --no-cache > "$out/$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "errors/$name.ab built"
    grep -E "^(error\[E_SEMANTIC\]|detail): $code:$detail${position:+:$position}\b" "$out/$name.log" >/dev/null ||
        fail "errors/$name.ab: no $code:$detail${position:+:$position}: $(head -4 "$out/$name.log")"
done
echo "const params: 24 copies, folded branches with left-side effects kept, a kernel copy with its launch bounds and its plain wrapper run on the CPU, two modules' private templates, 13 misuses refused"
