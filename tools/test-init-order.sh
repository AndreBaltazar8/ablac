#!/usr/bin/env bash
# Globals initialize in dependency order (through functions, methods, lambdas and
# other modules; the earliest declared first among those ready), and a cycle is
# global.initialization-cycle, at run time and under `#`.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/init-order"
output_directory="$project_root/build/init-order"
mkdir -p "$output_directory"

"$compiler" build "$cases/main.ab" -o "$output_directory/main"
output=$("$output_directory/main")
expected='init second
init first
init third
init fifth
init fourth
init factor
init sixth
init seventh
init ninth
init eighth
2 1 1 12 11 7 3 44 7 6
42 21 42 21 42'
[[ $output == "$expected" ]] || { echo "init order: output:"; echo "$output"; exit 1; }

# A global holding a function, called by name in another global's initializer
# (inferred and typed): the call reads that global, so it initializes first.
"$compiler" build "$cases/call-value.ab" -o "$output_directory/call-value"
output=$("$output_directory/call-value") ||
    { echo "init order: call-value exited with $?"; exit 1; }
[[ $output == $'leaf 7\nleaf 7' ]] ||
    { echo "init order: call-value output:"; echo "$output"; exit 1; }

# Globals a parameter default reads initialize before a global whose
# initializer leaves that argument out (function, extension and method), and so
# do the globals an extension function's body reads.
"$compiler" build "$cases/default-reads.ab" -o "$output_directory/default-reads"
output=$("$output_directory/default-reads") ||
    { echo "init order: default-reads exited with $?"; exit 1; }
[[ $output == '7 8 14 10' ]] ||
    { echo "init order: default-reads output:"; echo "$output"; exit 1; }

# A function address in a static table is a relocation, not a read: a vtable may
# hold methods that read it.
# These U32 tables contain absolute addresses. A 64-bit Linux PIE cannot
# link the fast object's R_X86_64_32 relocations. Check the fast object
# before running the optimized executable, which only needs word zero.
check_table() {
    local name=$1
    "$compiler" check "$cases/$name.ab"
    if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
        "$compiler" build --fast --emit object "$cases/$name.ab" -o "$output_directory/$name.fast.o"
        [[ -s $output_directory/$name.fast.o ]] || { echo "init order: missing $name.fast.o" >&2; exit 1; }
    fi
    (unset ABLA_TEST_FAST_BUILDS; "$compiler" build "$cases/$name.ab" -o "$output_directory/$name")
}
check_table static-table-address
output=$("$output_directory/static-table-address") ||
    { echo "init order: static-table-address exited with $?"; exit 1; }
[[ $output == $'8\ntrue' ]] ||
    { echo "init order: static-table-address output:"; echo "$output"; exit 1; }

check_table static-table-address-aliased
output=$("$output_directory/static-table-address-aliased") ||
    { echo "init order: static-table-address-aliased exited with $?"; exit 1; }
[[ $output == '8' ]] ||
    { echo "init order: static-table-address-aliased output:"; echo "$output"; exit 1; }

rejected() { # $1 = case, then the texts its diagnostics must contain
    local name=$1; shift
    if "$compiler" build "$cases/$name.ab" -o "$output_directory/invalid" \
        > "$output_directory/$name.err" 2>&1; then
        echo "init order: $name compiled"; exit 1
    fi
    for text in "$@"; do
        grep -qF -- "$text" "$output_directory/$name.err" ||
            { echo "init order: $name lacks '$text'"; cat "$output_directory/$name.err"; exit 1; }
    done
}
rejected invalid-cycle 'global.initialization-cycle:a2->b2->a2@0' 'invalid-cycle.ab:0:1'
rejected invalid-through-functions 'global.initialization-cycle:total->total' \
    'global.initialization-cycle:selfish->selfish'
rejected invalid-modules 'global.initialization-cycle:qy->px->qy' 'cycle-q.ab:'
rejected invalid-compile-time 'global.initialization-cycle:a2->b2->a2'
rejected invalid-call-value-cycle 'global.initialization-cycle:maker->node->maker'
rejected invalid-address-call 'global.initialization-cycle:selfish->selfish'
# Without a type annotation, lowering used to type the initializer forever.
rejected invalid-inferred-self 'global.initialization-cycle:f->f@0' 'invalid-inferred-self.ab:0:1'
rejected invalid-inferred-cycles 'global.initialization-cycle:first->second->first@0' \
    'global.initialization-cycle:called->called'
rejected invalid-inferred-compile-time 'global.initialization-cycle:f->f@0'
if grep -q 'E_EVAL' "$output_directory/invalid-compile-time.err"; then
    echo "init order: the cycle was evaluated under #"; exit 1
fi
echo "init order: dependency order through functions and modules; cycles rejected"
