#!/usr/bin/env bash
# A development build (-g --fast) under a debugger: stopped at a line, the frame is named after its function with
# its parameters, and every parameter and local reads as Abla wrote it (an instance's fields, a string's text, an
# int, a float, a nullable instance, an array's elements), and the backtrace names the callers. gdb where there is
# one (Linux), else lldb (macOS); neither: skipped.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
# CI passes a bare stage compiler, which has no launcher to find the standard library.
export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
out="$project_root/build/debug-variables"
rm -rf "$out"
mkdir -p "$out"

# Optimized line tables include inlined subprograms. A stale linkage name
# can leave .debug_names pointing at a name absent from the corresponding DIE.
cat > "$out/small.ab" <<'AB'
import "abla/io"
import "abla/process"

fun scale(x: int): int = x * 7
@noinline fun tally(x: int): int = scale(x) + 1
fun main { println("${tally(processArgumentCount())}") }
AB
"$compiler" build "$out/small.ab" -g --no-cache -o "$out/small"
[[ $("$out/small" one) == 8 ]]
nm "$out/small" > "$out/small.symbols"
grep -Eq '[[:space:]]_?small\.tally$' "$out/small.symbols" || {
    echo 'debug names: missing small.tally symbol' >&2
    exit 1
}
dumper=${ABLA_LLVM_TOOLS:-}/llvm-dwarfdump
if [[ ! -x $dumper ]]; then dumper=$(command -v llvm-dwarfdump || true); fi
if [[ -n $dumper ]]; then
    image="$out/small"
    if [[ $(uname -s) == Darwin ]]; then image="$image.dSYM"; fi
    "$dumper" --verify "$image" > "$out/verify.log" 2>&1 || {
        head -20 "$out/verify.log" >&2
        exit 1
    }
    echo 'debug names: optimized DWARF verified'
else
    echo 'debug names: skipping DWARF verification (llvm-dwarfdump unavailable)'
fi

(cd "$out" && "$compiler" build "$project_root/tests/cases/debug-variables/probe.ab" -o "$out/probe" -g --fast --no-cache)
[[ $("$out/probe") == pt=5 ]] || { echo 'debug variables: the probe did not run' >&2; exit 1; }
# macOS has no timeout.
limited() {
    if command -v timeout >/dev/null; then timeout 120 "$@"; else ABLA_MAX_SECONDS=120 "$project_root/tools/run-limited.sh" "$@"; fi
}
if command -v gdb >/dev/null 2>&1; then
    debugger=gdb
    limited gdb -q -batch -nx -ex 'set pagination off' -ex 'break probe.ab:18' -ex run -ex 'info args' \
        -ex 'info locals' -ex 'print *maybe' -ex 'print items.data[2]' -ex bt "$out/probe" > "$out/session.txt" 2>&1 || true
elif command -v lldb >/dev/null 2>&1; then
    debugger=lldb
    limited lldb -b -o 'breakpoint set -f probe.ab -l 18' -o run -o 'frame variable' -o 'frame variable *maybe' \
        -o 'expression -- items->data[2]' -o bt "$out/probe" > "$out/session.txt" 2>&1 || true
else
    echo 'debug variables: skipped (no gdb or lldb)'
    exit 0
fi
session=$(< "$out/session.txt")
missing=()
for expected in 'x = 2' 'y = 3' '"pt"' 'length = 2' 'total = 5' 'ratio = 3.75' '"pt=5"' '= 50' \
    'probe.describe' 'probe.main.lambda' 'probe.main' 'tag = 1' 'size = 1'; do
    [[ $session == *"$expected"* ]] || missing+=("$expected")
done
# The linker merges the program's and the runtime's name indexes: gdb drops a section that holds two.
# The frame names its parameters (gdb: `probe.describe (p=..., label=...)`; lldb names them in `frame variable`).
[[ $session != *"ignoring .debug_names"* ]] || missing+=('the name index (one merged .debug_names)')
[[ $session == *'label'* && $session == *'maybe'* && $session == *'items'* ]] || missing+=('the variable names')
if ((${#missing[@]})); then
    echo "debug variables ($debugger): not shown: ${missing[*]}" >&2
    cat "$out/session.txt" >&2
    exit 1
fi
echo "debug variables ($debugger): parameters, locals, an instance, a string, an array and the backtrace read as written"

# Arrays read by the kind in their header: instances' addresses, bools, f32s and numbers in 8-byte words, universal values.
"$compiler" build "$project_root/tests/cases/debug-variables/arrays.ab" --fast -g --no-cache -o "$out/arrays"
[[ $("$out/arrays" | tail -1) == 2 ]] || { echo 'debug variables: the arrays program did not run' >&2; exit 1; }
if [[ $debugger == gdb ]]; then
    limited gdb -q -batch -nx -ex 'set pagination off' -ex 'break arrays.ab:20' -ex run \
        -ex 'printf "points %d: %ld %ld\n", points.kind, points.data[0].x, points.data[1].y' \
        -ex 'printf "sparse %d: %ld\n", sparse.kind, sparse.data[0].y' \
        -ex 'printf "holes %d: %d %d\n", holes.kind, holes.boxed[0].tag, holes.boxed[1].tag' \
        -ex 'printf "flags %d: %d %d\n", flags.kind, flags.data[0], flags.data[1]' \
        -ex 'printf "halves %d: %.1f %.1f\n", halves.kind, halves.data[0].value, halves.data[1].value' \
        -ex 'printf "bytes %d: %ld %ld\n", bytes.kind, bytes.data[0], bytes.data[1]' \
        -ex 'printf "mixed %d: %ld %ld\n", mixed.kind, mixed.words[0], mixed.words[1]' \
        -ex 'printf "names %d: %d %ld\n", names.kind, names.data[1].tag, names.data[1].word1' \
        "$out/arrays" > "$out/arrays.session" 2>&1 || true
    grep -E '^(points|sparse|holes|flags|halves|bytes|mixed|names) [0-9]+: ' "$out/arrays.session" > "$out/arrays.seen" || true
    diff -u - "$out/arrays.seen" <<'EXPECTED' || { cat "$out/arrays.session" >&2; exit 1; }
points 7: 1 4
sparse 7: 6
holes 0: 8 1
flags 2: 1 0
halves 1: 1.5 2.5
bytes 1: 200 7
mixed 1: 41 42
names 0: 4 3
EXPECTED
else
    limited lldb -b -o 'breakpoint set -f arrays.ab -l 20' -o run -o 'expression -- points->data[1]->y' \
        -o 'expression -- (int)points->kind' "$out/arrays" > "$out/arrays.session" 2>&1 || true
    grep -Eq '= 4$' "$out/arrays.session" && grep -Eq '= 7$' "$out/arrays.session" ||
        { echo 'debug variables (lldb): an array of instances does not read by its kind' >&2; cat "$out/arrays.session" >&2; exit 1; }
fi
echo "debug variables ($debugger): arrays of instances, bools, numbers and universal values read by their kind"

# The values of each kind by the types the source gives them, captured variables, and each local only where it lives.
if [[ $debugger == gdb ]]; then
    source_file="$project_root/tests/cases/debug-variables/values.ab"
    "$compiler" build "$source_file" --fast -g --no-cache -o "$out/values"
    line() { grep -n "stop: $1\$" "$source_file" | cut -d: -f1; }
    # say NAME EXPRESSION: a line `NAME <value>`.
    commands=()
    say() { commands+=(-ex "echo $1\\040" -ex "output $2" -ex 'echo \n'); }
    text() { say "$1" "*$2.data@$2.length"; }
    at() { commands+=(-ex "tbreak values.ab:$(line "$1")" -ex continue); }
    commands=(-ex 'set pagination off' -ex 'break values.main' -ex run)
    at values
    say home customer.home.number; text street customer.home.street; say work customer.work; say scores 'customer.scores.data[1]'
    say chain customer.chain.next.value; say held customer.shape.class; say shape shape.class; say side '(*(Square_ref)&shape).side'
    say found found.class; say missing missing.class
    say color color; say wire wire; say field customer.color.value; say ratio customer.ratio
    text nickname nickname.value; say null noName.tag; say score score.value
    say ages ages.size; say rui 'ages.values.data[1]'; say visits 'customer.visits.table.values.data[0]'
    say total total; say theme theme; text title title
    commands+=(-ex 'echo type\040' -ex 'whatis box' -ex 'echo type\040' -ex 'whatis ages')
    at lambda
    say calls calls; text label label
    at 'after lambda'
    say after calls
    at inner
    say shadowing value; commands+=(-ex 'echo inner:\n' -ex 'info locals')
    at outer
    say shadowed value; commands+=(-ex 'echo outer:\n' -ex 'info locals')
    at late
    say declared late
    at ended
    say last x; say last share; say last kept; say last half; say last never; say last large
    commands+=(-ex 'tbreak values.twice' -ex continue -ex finish)
    limited gdb -q -batch -nx "${commands[@]}" "$out/values" > "$out/values.session" 2>&1 || true
    sed -E 's/0x[0-9a-f]+ </</; s/\((void \*|[A-Za-z]+_ref)\) //' "$out/values.session" | sed -nE \
        '/^(home|street|work|scores|chain|held|shape|side|found|missing|color|wire|field|ratio|nickname|null|score|ages|rui|visits|total|theme|title|type|calls|label|after|shadowing|shadowed|declared|last|value) /p; /^(inner|outer):/p; s/^Value returned is \$1 = /finish /p' > "$out/values.seen"
    diff -u - "$out/values.seen" <<'EXPECTED' || { cat "$out/values.session" >&2; exit 1; }
home 12
street "Rua Nova"
work 0x0
scores 5
chain 2
held <Circle>
shape <Square>
side 8
found <Ok<int>>
missing <Err<int>>
color Green
wire High
field Blue
ratio 1.5
nickname "aninha"
null 1
score 9
ages 2
rui 42
visits 3
total 12
theme Green
title "second 12"
type type = struct Box<string>
type type = struct Map<string, int>
calls 41
label "sum"
after 43
shadowing 300
inner:
value = 300
value = 3
shadowed 3
outer:
value = 3
declared 10
last 4
last 3
last 5
last 1.5
last 10
last true
finish 42
EXPECTED
    # Only an explicit -g keeps values until the return, at a cost: plain --fast has other code, and the cache holds both apart.
    for asked in plain -g plain; do
        flags=(--fast)
        [[ $asked == plain ]] || flags+=("$asked")
        env -u ABLA_DEBUG "$compiler" build "$source_file" "${flags[@]}" --cache-dir "$out/cache" -o "$out/asked"
        limited gdb -q -batch -nx -ex "break values.ab:$(line ended)" -ex run -ex 'echo never\040' -ex 'output never' -ex 'echo \n' \
            "$out/asked" 2>&1 | sed -n "s/^never /$asked /p"
    done > "$out/asked.seen"
    diff -u - "$out/asked.seen" <<'EXPECTED'
plain <optimized out>
-g 10
plain <optimized out>
EXPECTED
    # `next` goes down the statements: none of them has the line of the function's first.
    limited gdb -q -batch -nx -ex 'break values.captured' -ex run -ex next -ex next -ex next "$out/values" > "$out/steps.session" 2>&1 || true
    sed -nE 's/^([0-9]+)[[:space:]].*/\1/p' "$out/steps.session" > "$out/steps.seen"
    [[ $(wc -l < "$out/steps.seen") -ge 4 ]] && sort -n -u -c "$out/steps.seen" ||
        { echo 'debug variables (gdb): next went back to an earlier line' >&2; cat "$out/steps.session" >&2; exit 1; }
    echo "debug variables (gdb): fields, interfaces, enums, nullables, maps, globals, captured variables, scopes, values after their last use and finish's value read as written"
fi

# Stop at one non-inlined call per iteration and inspect the caller. The
# marker calls after the loops must see none of the loop bindings.
if [[ $debugger == gdb ]]; then
    "$compiler" build "$project_root/tests/cases/debug-variables/loops.ab" --fast -g --no-cache -o "$out/loops"
    cat > "$out/loops.gdb" <<'GDB'
set pagination off
set $hit = 0
break loops.show
commands
silent
set $hit = $hit + 1
up-silently
if $hit == 3 || $hit == 6 || $hit == 9 || $hit == 18 || $hit == 21
  echo after\n
  info locals
else
  if $hit == 4 || $hit == 5
    printf "array %ld\n", item
  else
    if $hit == 7 || $hit == 8
      printf "map %ld %ld\n", key, value
    else
      if $hit == 19 || $hit == 20 || $hit == 22 || $hit == 23
        printf "indexed %ld %ld\n", pos, element
      else
        printf "range or nested %ld\n", i
      end
    end
  end
end
continue
end
run
GDB
    limited gdb -nx -batch -x "$out/loops.gdb" "$out/loops" >"$out/loops.session" 2>&1 ||
        { cat "$out/loops.session" >&2; exit 1; }
    if grep -E '^(i|item|key|value|pos|element|abla .*) = ' "$out/loops.session"; then
        echo 'debug variables: loop name outside its scope or generated name visible' >&2
        exit 1
    fi
    grep -E '^(range or nested |array |map [0-9]|indexed |after$)' "$out/loops.session" >"$out/seen"
    diff -u - "$out/seen" <<'EXPECTED'
range or nested 7
range or nested 8
after
array 11
array 12
after
map 3 31
map 4 41
after
range or nested 1
range or nested 11
range or nested 12
range or nested 1
range or nested 2
range or nested 11
range or nested 12
range or nested 2
after
indexed 0 11
indexed 1 12
after
indexed 0 11
indexed 1 12
EXPECTED
    echo 'debug variables (gdb): loop bindings, shadowing and scope passed'
fi
