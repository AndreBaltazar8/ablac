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
    'probe.describe' 'probe.main.lambda' 'probe.main' 'tag = 1' 'word0 =' 'word1 ='; do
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
