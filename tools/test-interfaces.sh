#!/usr/bin/env bash
# Interfaces: a class's `: Shape, Named` conformance and `extend`, inheritance,
# resource interfaces (dropped through their class), sealed interfaces and
# exhaustive `when (x) { is A -> … }`, the implicit
# upcast, calls through an interface value (the class's method, an extension
# function or the interface's default body), `as?`, other modules, `#` in both
# tiers (the same results at compile time, and lifted values), the compiler
# API, and the diagnostics.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/interfaces"
output_directory="$project_root/build/interfaces"
mkdir -p "$output_directory"

runs() { # $1 = case, $2 = expected output; $3 = ABLA_COMPILE_EVAL; exit 42 unless $4
    local name=$1 expected=$2 mode=${3:-interp} want=${4:-42} output status
    ABLA_COMPILE_EVAL=$mode "$compiler" build "$cases/$name.ab" \
        -o "$output_directory/${name//\//-}-$mode" --no-cache
    set +e
    output=$("$output_directory/${name//\//-}-$mode")
    status=$?
    set -e
    [[ $status == "$want" ]] || { echo "interfaces: $name ($mode) exited with $status"; exit 1; }
    [[ $output == "$expected" ]] ||
        { echo "interfaces: $name ($mode) printed:"; echo "$output"; exit 1; }
}
rejected() { # $1 = case, then the texts its diagnostics must contain
    local name=$1 log; shift
    log="$output_directory/${name//\//-}.err"
    if "$compiler" build "$cases/$name.ab" -o "$output_directory/invalid" \
        --no-cache > "$log" 2>&1; then
        echo "interfaces: $name compiled"; exit 1
    fi
    for text in "$@"; do
        grep -qF -- "$text" "$log" ||
            { echo "interfaces: $name lacks '$text'"; cat "$log"; exit 1; }
    done
}

runs conformance "3 true false"
runs one-line "9 xt"
runs modules/main "shape of 12 true shape of 12"
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
dispatched="14 shape of 4 circle square 2 circle square 3 true true true"
for mode in interp jit; do
    runs dispatch "$dispatched"$'\n'"$dispatched" "$mode"
    runs extend " (1, 2)! #abla! true"$'\n'" (1, 2)! #abla! true" "$mode"
    runs lift "shape of 12 21 true" "$mode"
    runs inheritance "45 24 cube of 8 shape of 9 cube of 8 cube true"$'\n'"45 24 cube of 8 shape of 9 cube of 8 cube true" "$mode"
    runs implementers " a1 a2 b2 b1 i4 i3 j3 i3 true"$'\n'" a1 a2 b2 b1 i4 i3 j3 i3 true" "$mode"
    runs index-edits "15 #abla" "$mode"
    runs sealed "(2 + 3 * -4) = -10; square 2 round 9 none"$'\n'"(2 + 3 * -4) = -10; square 2 round 9 none" "$mode"
    runs direct-default $'shape of 9 18 shape of 9 18\nsolid of 6 shape of 1 x\nshape of 4 48 q' "$mode" 0
    runs api $'shape of 4\npoint\nsquare 3\n Shape Labeled | Square Point | area:method describe:default | area:extension describe:extension | false' "$mode" 0
done
runs resource-generic $'got 3\nnegative\nint 7\ndrop 3'
runs resource $'peek 3 file 3\nfinishing 80\nclose socket 80\nfinishing 3\nclose file 3\nsum 83\nkept 22\nmany 16\nclose file 7\nclose socket 9\nclose socket 22'
rejected sealed-missing 'when.non-exhaustive:Shape' 'help: no arm for `is Circle`: add them, or an `else`'
rejected sealed-missing-null 'when.non-exhaustive:nullable:Shape' 'help: `Shape?` can be null: add a `null` arm, or an `else`'
rejected sealed-missing-generic 'when.non-exhaustive:Result<i64>' 'help: no arm for `is Err<' '`, `is Pending<'
rejected open-is 'when.non-exhaustive:Shape'
rejected is-type 'when.is-type@' ':Shape:Label'
rejected sealed-foreign/main 'interface.sealed-foreign:Shape:Circle'
rejected missing-member 'interface.missing-member:Shape.area:Square' 'missing-member.ab:5:1'
rejected member-signature 'interface.member-signature:Shape.scaled:Square:function:(f64)->f64' \
    'member-signature.ab:6:5'
rejected inferred-result 'interface.member-signature:Counter.count:Words'
rejected member-untyped 'interface.member-untyped:Closer.close' 'member-untyped.ab:2:5'
rejected unknown 'interface.unknown:Square:Point' 'interface.unknown:Square:Drawable'
rejected duplicate 'interface.duplicate:Square:Shape'
# Each repeated name has one site per declaration. A misplaced array in
# this list used to compare each element with every earlier element.
rejected repeated 'interface.duplicate:Child:Named' 'interface.unknown:Child:Missing' \
    'interface.duplicate:Box:Named' 'interface.unknown:Box:Missing'
for line in 2 3 4; do
    [[ $(grep -cF "repeated.ab:$line:1" "$output_directory/repeated.err") == 2 ]] ||
        { echo "interfaces: expected one duplicate and one unknown on line $line"; cat "$output_directory/repeated.err"; exit 1; }
done
rejected resource-into-plain 'interface.resource-into-plain:Closer:Ticket'
# A class a resource field makes affine: directly, through a generic's type
# argument, and through an array or a map of resources.
rejected affine-into-plain 'interface.affine-into-plain:Outcome:Kept' 'affine-into-plain.ab:9:1'
rejected affine-into-plain-generic 'interface.affine-into-plain:Result<Ticket>:Ok<Ticket>'
rejected affine-into-plain-array 'interface.affine-into-plain:Bag<Ticket>:Many<Ticket>'
rejected affine-into-plain-map 'interface.affine-into-plain:Store:Desk'
# Through a class that holds one, a nullable field, and `extend`.
rejected affine-into-plain-transitive 'interface.affine-into-plain:Named:Outer'
rejected affine-into-plain-nullable 'interface.affine-into-plain:Named:Maybe'
rejected affine-into-plain-extend 'interface.affine-into-plain:Named:Kept' \
    'affine-into-plain-extend.ab:14:1'
for name in affine-into-plain affine-into-plain-generic affine-into-plain-array affine-into-plain-map \
    affine-into-plain-transitive affine-into-plain-nullable affine-into-plain-extend; do
    [[ $(grep -c '^error\[' "$output_directory/$name.err") == 1 ]] ||
        { echo "interfaces: $name reported more than one error"; cat "$output_directory/$name.err"; exit 1; }
done
# A sealed generic interface: the classes that conform to it are the generic classes applied to the subject's type arguments, made or not.
runs sealed-generic-ok "" interp 42
rejected sealed-generic-missing 'when.non-exhaustive' 'no arm for `is Err<'
rejected sealed-generic-is-subject 'when.is-type'
[[ $(grep -c '^error\[' "$output_directory/sealed-generic-is-subject.err") == 1 ]] ||
    { echo "interfaces: an is-arm of the subject's own type has more than one error"; cat "$output_directory/sealed-generic-is-subject.err"; exit 1; }
rejected inheritance-cycle 'interface.inheritance-cycle:A' 'interface.inheritance-cycle:B'
rejected inheritance-resource 'interface.inheritance-resource:Labeled:Handle'
rejected member-conflict 'interface.member-conflict:Solid.area:Shape' 'member-conflict.ab:6:5'
rejected default-ambiguous 'interface.default-ambiguous:hello:Both'
[[ $(grep -c 'interface.default-ambiguous' "$output_directory/default-ambiguous.err") == 1 ]] ||
    { echo "interfaces: default-ambiguous reported more than once"; exit 1; }
rejected plain-into-resource 'interface.plain-into-resource:Handle:Plain'
rejected drop-member 'interface.drop-member:Handle'
rejected cast-resource 'interface.cast-resource@'
rejected cast-resource-identity 'interface.cast-resource@'
# A `var` subject of an `is` arm keeps its declared type, and its calls are that type's (tests/cases/modules/refinement-var-subject.ab,
# interp/jit/auto rows in expected-pass.txt); a `val` has the arm's.
"$compiler" build "$project_root/tests/cases/modules/refinement-var-subject.ab" -o "$output_directory/refinement-var-subject" --no-cache
set +e
output=$("$output_directory/refinement-var-subject")
status=$?
set -e
[[ $status == 42 && $output == "shape-size any any/any any any 11 kept" ]] ||
    { echo "interfaces: refinement-var-subject ($status) printed: $output"; exit 1; }
rejected not-conforming 'function.argument:measure@'
rejected cast-impossible 'interface.cast@' ':Shape:Label' 'cast-impossible.ab:19:17'
rejected extend-unknown 'interface.extend-unknown:Missing'
rejected extend-missing 'interface.missing-member:Shape.area:Square' 'extend-missing.ab:7:1'
echo "interfaces: conformance, extend, inheritance, implementers (extend before/after the class, through an ancestor), resource interfaces, sealed + is, dispatch, defaults (through an interface and on a class value), as?, modules, # (both tiers), lift, compiler API, diagnostics"
