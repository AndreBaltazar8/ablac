#!/usr/bin/env bash
# Code generation units (src/codegen_units.ab): a fast build cut into eight
# units after optimization runs as the one-object build does and defines the
# same symbols, and building it twice gives the same bytes. Native programs,
# and WebAssembly modules with and without exception handling.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
output_directory="$project_root/build/codegen-units"
rm -rf "$output_directory"
mkdir -p "$output_directory/again"
cd "$project_root"
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
# Units without the code generation cache (tools/test-codegen-cache.sh has it).
export ABLA_CODEGEN_CACHE=0
if command -v node >/dev/null 2>&1; then wasm_runner=node; else wasm_runner=bun; fi
fail() {
    echo "codegen units: $1" >&2
    exit 1
}
one() { ABLA_CODEGEN_UNITS=1 "$@"; }
# (Every module is cut, however small, and says so.)
units() { ABLA_CODEGEN_UNITS=8 ABLA_CODEGEN_UNITS_MINIMUM=0 ABLA_CODEGEN_UNITS_TRACE=1 "$@"; }
# A program's defined external symbols, without the names units give locals.
symbols() { llvm-nm -g --defined-only "$1" | awk '{print $NF}' | grep -v '__abla_unit\.' | sort; }

# A native HTTP handler with a typed JSON body falls between 80k and
# 150k IR instructions. Check the single-object and four-unit cache keys
# against each other, and compare fresh outputs at two worker counts.
if [[ $(uname -sm) == 'Linux x86_64' ]]; then
    (
        unset ABLA_CODEGEN_UNITS ABLA_CODEGEN_UNITS_MINIMUM
        export ABLA_CODEGEN_UNITS_TRACE=1
        # A compiler without the launcher looks for the standard library in the current directory.
        export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
        cd "$output_directory"
        compiler_path=$compiler
        [[ $compiler == /* ]] || compiler_path="$project_root/$compiler"
        cat > medium.ab <<'AB'
import "abla/json/records"
import "abla/result"
import "abla/http"
import "abla/http/event"
import "abla/io"
import "abla/net"

class Reply(val method: string)
fun answer(request: HttpRequest): HttpResponse =
    if (jsonDecodeAs<Reply>(request.body) is Err) httpText("bad", 400) else httpJson(jsonEncodeAs(Reply(request.method)).unwrap())

fun main: int {
    val router = httpRouter()
    router.get("/", answer)
    val server = httpEventServer(router, ipv4Loopback(0))
    if (server.listenError() != 0) return 1
    server.stop()
    println(answer(HttpRequest("GET", "/", "", [], "{\"method\":\"GET\"}", [], [])).body)
    0
}
AB
        medium_build() {
            local name=$1
            shift
            "$compiler_path" build --fast medium.ab --cache-dir medium-cache -o "$name" "$@" 2>"$name.log" ||
                { cat "$name.log" >&2; fail "medium $name"; }
            local got
            got=$(./"$name") || fail "medium $name exit"
            [[ $got == '{"method":"GET"}' ]] || fail "medium $name result"
        }
        ABLA_CODEGEN_JOBS=1 medium_build single
        if grep -q 'units and the data' single.log; then fail "medium with one job split"; fi
        if (( $(nproc) >= 3 && ${ABLA_NATIVE_JOBS:-2} >= 2 && ${ABLA_CODEGEN_JOBS:-2} >= 2 )) &&
            awk '/^MemAvailable:/{ok=$2>=262144} END{exit !ok}' /proc/meminfo; then
            ABLA_CODEGEN_JOBS=2 medium_build two
            grep -q '4 units and the data, .* 2 at once' two.log || fail "medium reused single or missed split"
            ABLA_NATIVE_JOBS=1 medium_build again-single --no-cache
            cmp single again-single || fail "medium single changed"
            medium_build parallel-fresh --no-cache
            grep -q '4 units and the data' parallel-fresh.log || fail "medium fresh did not split"
            cmp two parallel-fresh || fail "medium changed with worker count"
            medium_build debug --no-cache -g
            grep -q '4 units and the data' debug.log || fail "medium debug did not split"
        fi
    )
fi

# Native units use the module held in process for Linux and Mach-O executables.
native_cases=()
if [[ $(uname) == Darwin || $(uname) == Linux ]]; then
    # Exercise the release aggregate stores and elided slots against the
    # development path, including nullable and rope comparisons with "".
    mixed=tests/cases/codegen-units/mixed
    one "$compiler" build "$mixed.ab" -o "$output_directory/mixed" --no-cache
    units "$compiler" build "$mixed.ab" -o "$output_directory/mixed-fast" --fast --no-cache
    for program in mixed mixed-fast; do
        "$output_directory/$program" > "$output_directory/$program.out"
        cmp "$mixed.expected" "$output_directory/$program.out" || fail "$program output differs"
    done
    native_cases=(closure-captures collections classes defer strings-runtime global-init-template-call)
fi
for case in "${native_cases[@]}"; do
    source="tests/cases/modules/$case.ab"
    one "$compiler" build "$source" -o "$output_directory/$case-one" --fast --no-cache --sidecar
    units "$compiler" build "$source" -o "$output_directory/$case-units" --fast --no-cache --sidecar \
        2> "$output_directory/$case.trace" || { cat "$output_directory/$case.trace" >&2; fail "$case: the units build failed"; }
    grep -q '^codegen units: 8 units' "$output_directory/$case.trace" || fail "$case was not cut into units"
    # (At another path: the object names no directory.)
    units "$compiler" build "$source" -o "$output_directory/again/$case" --fast --no-cache --sidecar 2> /dev/null
    cmp -s "$output_directory/$case-units.o" "$output_directory/again/$case.o" ||
        fail "$case: two builds in units differ"
    ! LC_ALL=C grep -q "$output_directory" "$output_directory/$case-units.o" ||
        fail "$case: the object names the directory it was built in"
    set +e
    expected=$("$output_directory/$case-one" 2>&1)
    expected_status=$?
    actual=$("$output_directory/$case-units" 2>&1)
    actual_status=$?
    set -e
    [[ $expected == "$actual" && $expected_status == "$actual_status" ]] ||
        fail "$case: in units it exited $actual_status (not $expected_status) or printed otherwise"
    cmp -s <(symbols "$output_directory/$case-one") <(symbols "$output_directory/$case-units") ||
        fail "$case: the defined symbols differ"
    # macOS: the object is an archive of the units (the data's, and those of
    # the 8 of functions that have any: they go to units by their source
    # file, so a small program leaves some empty), whose members with DWARF the
    # executable's debug map names.
    if [[ $(uname) == Darwin ]]; then
        members=$(llvm-ar t "$output_directory/$case-units.o")
        [[ $members == unit0.o$'\n'* && $(wc -l <<< "$members") -ge 3 ]] ||
            fail "$case: the object is not an archive of the units: $members"
        # (A unit of only the backend's own functions has no DWARF.)
        named=$(nm -ap "$output_directory/$case-units" | sed -n "s#.* OSO $output_directory/$case-units.o(\(.*\))\$#\1#p")
        [[ -n $named ]] || fail "$case: the debug map names no unit"
        for member in $named; do
            [[ $'\n'$members$'\n' == *$'\n'$member$'\n'* ]] || fail "$case: the debug map names $member, not a member"
        done
    fi
done

# The release compiler workers read one shared bitcode lazily, retain their
# planned functions, then run O2 on that small module. Exercise the data-only
# part, a cross-part call, deterministic objects and rejection of a short plan.
if [[ $(uname) == Linux ]]; then
    release="$output_directory/release"
    mkdir -p "$release/again"
    native_triple=$(llvm-config --host-target)
    cat > "$release/input.ll" <<EOF
target triple = "$native_triple"
@answer = internal global i64 40
define internal i64 @left() {
  %value = load i64, ptr @answer
  %next = add i64 %value, 1
  ret i64 %next
}
define i32 @main() {
  %value = call i64 @left()
  %next = add i64 %value, 1
  %result = trunc i64 %next to i32
  ret i32 %result
}
EOF
    llvm-as "$release/input.ll" -o "$release/input.bc"
    "$compiler" --aot-plan "$release/input.bc" 1 --sizes > "$release/sizes"
    cmp <(printf '0\n4\n') "$release/sizes" || fail "expected the maximum function size in a shared unit"
    "$compiler" --aot-plan "$release/input.bc" 2
    cmp <(printf '1\n2\n') "$release/input.bc.plan" || fail "the release plan differs"
    "$compiler" --aot-plan "$release/input.bc" 2 --sizes > "$release/sizes"
    cmp <(printf '0\n3\n4\n') "$release/sizes" || fail "largest function sizes differ"
    cmp <(printf '1\n2\n') "$release/input.bc.plan" || fail "launch hints changed unit ownership"
    for part in 0 1 2; do
        "$compiler" --aot-object "$release/input.bc" "$release/$part.o" "$release/input.bc.plan" "$part"
        "$compiler" --aot-object "$release/input.bc" "$release/again/$part.o" "$release/input.bc.plan" "$part"
        cmp "$release/$part.o" "$release/again/$part.o" || fail "release part $part differs"
    done
    ld.lld --threads=1 -r "$release/0.o" "$release/1.o" "$release/2.o" -o "$release/combined.o"
    clang "$release/combined.o" -o "$release/program"
    set +e
    "$release/program"
    status=$?
    set -e
    [[ $status == 42 ]] || fail "the release parts returned $status, not 42"
    printf '1\n' > "$release/short-plan"
    if "$compiler" --aot-object "$release/input.bc" "$release/bad.o" "$release/short-plan" 1; then
        fail "the release worker accepted a short plan"
    fi
    [[ ! -e $release/bad.o ]] || fail "the failed release worker left an object"

    # Function/data aliases must keep their identity when their definitions
    # and address comparisons land in different workers, including addresses
    # stored in the data-only unit. Compare with the unsplit LLVM build.
    aliases="$release/aliases"
    mkdir -p "$aliases/again"
    {
        printf 'target triple = "%s"\n' "$native_triple"
        cat tests/cases/codegen-units/alias-address.ll
    } > "$aliases/input.ll"
    llvm-as "$aliases/input.ll" -o "$aliases/input.bc"
    "$compiler" --aot-object "$aliases/input.bc" "$aliases/whole.o"
    clang "$aliases/whole.o" -o "$aliases/whole"
    "$aliases/whole" || fail "the whole-module alias address fixture failed"
    "$compiler" --aot-plan "$aliases/input.bc" 4
    for part in 0 1 2 3 4; do
        "$compiler" --aot-object "$aliases/input.bc" "$aliases/$part.o" "$aliases/input.bc.plan" "$part"
        "$compiler" --aot-object "$aliases/input.bc" "$aliases/again/$part.o" "$aliases/input.bc.plan" "$part"
        cmp "$aliases/$part.o" "$aliases/again/$part.o" || fail "alias part $part differs"
    done
    ld.lld --threads=1 -r "$aliases/0.o" "$aliases/1.o" "$aliases/2.o" \
        "$aliases/3.o" "$aliases/4.o" -o "$aliases/combined.o"
    clang "$aliases/combined.o" -o "$aliases/program"
    "$aliases/program" || fail "alias addresses differ after splitting"
    # Native development units are force-loaded from an archive. A foreign
    # weak reference must still resolve to the owning member's strong alias.
    llvm-ar rcsD "$aliases/units.a" "$aliases/0.o" "$aliases/1.o" \
        "$aliases/2.o" "$aliases/3.o" "$aliases/4.o"
    clang -Wl,--whole-archive "$aliases/units.a" -Wl,--no-whole-archive \
        -o "$aliases/archived"
    "$aliases/archived" || fail "alias addresses differ through the units archive"
fi

# Each link stays on one thread: a thread per CPU, with the launcher's stack each,
# runs a many-core machine out of the 4 GiB address space ("Resource temporarily
# unavailable"), and how many start depends on the machine's load.
linkers="$output_directory/linkers"
mkdir -p "$linkers"
real_wasm_ld=$(command -v wasm-ld)
cat > "$linkers/wasm-ld" <<EOF
#!/usr/bin/env bash
[[ " \$* " == *" --threads=1 "* ]] || { echo "wasm-ld without --threads=1: \$*" >> "$linkers/unbounded"; }
exec "$real_wasm_ld" "\$@"
EOF
chmod +x "$linkers/wasm-ld"
export PATH="$linkers:$PATH"

# WebAssembly: the modules land in build/codegen-units/wasm, kept aside per build.
wasm_build() { # $1 = one or units, $2 = where to keep the modules
    rm -rf "$output_directory/wasm"
    mkdir -p "$output_directory/wasm"
    "$1" "$compiler" build tests/cases/codegen-units/wasm-build.ab \
        -o "$output_directory/wasm-driver" --no-cache 2> "$output_directory/$2.trace" ||
        { cat "$output_directory/$2.trace" >&2; fail "the WebAssembly build ($2) failed"; }
    "$output_directory/wasm-driver"
    mv "$output_directory/wasm" "$output_directory/$2"
}
wasm_build one wasm-one
wasm_build units wasm-units
wasm_build units wasm-again
[[ $(grep -cE '^codegen units: 8 units.*\(wasm(-eh)?\)' "$output_directory/wasm-units.trace") == 2 ]] ||
    fail "the WebAssembly modules were not cut into units"
for module in unwinding plain; do
    cmp -s "$output_directory/wasm-units/$module.wasm" "$output_directory/wasm-again/$module.wasm" ||
        fail "$module.wasm: two builds in units differ"
    [[ $("$wasm_runner" tests/cases/codegen-units/interface.mjs "$output_directory/wasm-one/$module.wasm") == \
       $("$wasm_runner" tests/cases/codegen-units/interface.mjs "$output_directory/wasm-units/$module.wasm") ]] ||
        fail "$module.wasm: the imports or exports differ"
    [[ $("$wasm_runner" tests/cases/stm/unwinding/sections.mjs "$output_directory/wasm-one/$module.wasm") == \
       $("$wasm_runner" tests/cases/stm/unwinding/sections.mjs "$output_directory/wasm-units/$module.wasm") ]] ||
        fail "$module.wasm: the tag section differs"
done
[[ $("$wasm_runner" tests/cases/stm/run.mjs "$output_directory/wasm-units/unwinding.wasm") == 0 ]] ||
    fail "unwinding.wasm in units: checks failed"
[[ ! -e $linkers/unbounded ]] || fail "$(cat "$linkers/unbounded")"
echo "codegen units: ${native_cases[*]:+native and }WebAssembly (exception handling too) as one unit and as eight: same results, symbols and interface; reproducible; release workers plan, share data and call across parts"
