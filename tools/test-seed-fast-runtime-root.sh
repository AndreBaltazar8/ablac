#!/usr/bin/env bash
# tools/seed-fast-runtime.sh writes only to the source tree it is in, and removes nothing it should not. Made-up trees and
# a stub compiler: no compiler is built or run. Every case runs, so a failure names each case it affects. Paths have
# spaces. Hosts other than Linux x86-64 only check that the script skips.
set -euo pipefail
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/seed root test.XXXXXX")
work=$(cd -- "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
stub="$work/stub compiler"
cat > "$stub" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
{
    printf 'sysroot=%s\n' "${ABLA_SYSROOT-<unset>}"
    printf 'stdlib=%s\n' "${ABLA_STDLIB-<unset>}"
    printf 'seed=%s cache=%s\n' "${ABLA_SEED_FAST_RUNTIME-<unset>}" "${ABLA_CACHE_DIR:+set}"
} >> "$STUB_LOG"
[[ ${STUB_FAIL:-} != 1 ]] || exit 1
entry=debug
case " $* " in *' --no-debug '*) entry=no-debug ;; esac
[[ ${STUB_ONE_ENTRY:-} != 1 ]] || entry=only
mkdir -p "$ABLA_SYSROOT/fast-runtime-v1/$entry"
echo made-up > "$ABLA_SYSROOT/fast-runtime-v1/$entry/record"
STUB
chmod +x "$stub"

fail() { echo "    $1" >&2; exit 1; }
# A made-up source tree for the case, holding the script under test.
new_tree() {
    case_directory="$work/$1"
    tree="$case_directory/a tree"
    other="$case_directory/other tool chain"
    log="$case_directory/stub.log"
    output="$case_directory/output"
    mkdir -p "$tree/tools" "$tree/stdlib" "$tree/runtime" "$tree/src" "$other" "$case_directory/tmp"
    : > "$tree/src/orc_main.ab"
    cp "$project_root/tools/seed-fast-runtime.sh" "$tree/tools/"
    : > "$log"
}
keep() { mkdir -p "$1" && echo keep > "$1/keep"; }
kept() { [[ -f $1/keep && $(cat "$1/keep") == keep ]] || fail "$1/keep was removed or changed"; }
# seed [NAME=value ...]: runs the tree's script with this test's bash; sets $status.
seed() {
    status=0
    env -u ABLA_SYSROOT -u ABLA_STDLIB STUB_LOG="$log" TMPDIR="$case_directory/tmp" "$@" \
        "$BASH" "$tree/tools/seed-fast-runtime.sh" "$stub" > "$output" 2>&1 || status=$?
}
lines() { grep -c -- "$1" "$2" || true; }
succeeded() {
    [[ $status == 0 ]] || fail "exit $status: $(cat "$output")"
    [[ -s "$tree/fast-runtime-v1/debug/record" && -s "$tree/fast-runtime-v1/no-debug/record" ]] || fail "the tree lacks the two entries"
    [[ $(lines "^sysroot=$tree\$" "$log") == 2 ]] || fail "the compiler did not get this tree as ABLA_SYSROOT: $(grep '^sysroot=' "$log")"
    [[ $(lines '^seed=1 cache=set$' "$log") == 2 ]] || fail "the compiler did not get the seeding settings"
}
refused() {
    [[ $status != 0 ]] || fail "it was not refused: $(cat "$output")"
    [[ $(lines 'nothing removed' "$output") == 1 ]] || fail "no refusal message: $(cat "$output")"
    [[ ! -s $log ]] || fail "the compiler ran"
}

case_missing_directory() {
    new_tree missing; seed; succeeded
    [[ $(lines 'ignoring ABLA_SYSROOT' "$output") == 0 ]] || fail "a message about ABLA_SYSROOT without one"
}
case_old_entries_replaced() {
    new_tree reseed; keep "$tree/fast-runtime-v1/old"; seed; succeeded
    [[ ! -e "$tree/fast-runtime-v1/old" ]] || fail "an old entry stayed"
}
case_link_inside_is_not_followed() {
    new_tree inner; keep "$other/kept"; mkdir -p "$tree/fast-runtime-v1"
    ln -s "$other/kept" "$tree/fast-runtime-v1/link"
    seed; succeeded; kept "$other/kept"
}
case_inherited_other_sysroot() {
    new_tree inherited; keep "$other/fast-runtime-v1"
    seed ABLA_SYSROOT="$other" MADE_UP_SETTING=not-to-be-shown
    kept "$other/fast-runtime-v1"
    [[ $(ls "$other/fast-runtime-v1") == keep ]] || fail "something was written into the inherited folder"
    succeeded
    [[ $(lines 'ignoring ABLA_SYSROOT=' "$output") == 1 && $(grep -c '' "$output") == 1 ]] || fail "not exactly one line: $(cat "$output")"
    [[ $(lines 'not-to-be-shown' "$output") == 0 ]] || fail "another setting's value was printed"
}
case_inherited_same_tree_spelled_with_dots() {
    new_tree dots; seed ABLA_SYSROOT="$tree/./tools/.."; succeeded
    [[ $(lines 'ignoring ABLA_SYSROOT' "$output") == 0 ]] || fail "the same folder was reported as another"
}
case_inherited_same_tree_through_a_link() {
    new_tree linked-spelling; ln -s "$tree" "$case_directory/link to tree"
    seed ABLA_SYSROOT="$case_directory/link to tree"; succeeded
    [[ $(lines 'ignoring ABLA_SYSROOT' "$output") == 0 ]] || fail "the same folder was reported as another"
}
case_inherited_stdlib_is_unset() {
    new_tree stdlib; seed ABLA_STDLIB="$other/stdlib"; succeeded
    [[ $(lines '^stdlib=<unset>$' "$log") == 2 ]] || fail "the compiler got ABLA_STDLIB: $(grep '^stdlib=' "$log")"
}
case_directory_is_a_link() {
    new_tree link; keep "$other/target"; ln -s "$other/target" "$tree/fast-runtime-v1"
    seed; refused
    [[ -L "$tree/fast-runtime-v1" ]] || fail "the link was removed"
    kept "$other/target"
}
case_directory_is_a_dangling_link() {
    new_tree dangling; ln -s "$other/not there" "$tree/fast-runtime-v1"
    seed; refused
    [[ -L "$tree/fast-runtime-v1" && ! -e "$other/not there" ]] || fail "the link was removed or its target was made"
}
case_directory_is_a_file() {
    new_tree file; echo keep > "$tree/fast-runtime-v1"; seed; refused
    [[ -f "$tree/fast-runtime-v1" && $(cat "$tree/fast-runtime-v1") == keep ]] || fail "the file was removed or changed"
}
not_a_tree() { # name, path to take away
    new_tree "$1"; keep "$tree/fast-runtime-v1"; rm -rf "${tree:?}/$2"; seed; refused; kept "$tree/fast-runtime-v1"
}
case_no_stdlib() { not_a_tree no-stdlib stdlib; }
case_no_runtime() { not_a_tree no-runtime runtime; }
case_no_compiler_entry() { not_a_tree no-entry src/orc_main.ab; }
case_failed_build() {
    new_tree failed; keep "$tree/fast-runtime-v1/old"; seed STUB_FAIL=1
    [[ $status == 1 && $(lines 'the --debug build failed' "$output") == 1 ]] || fail "exit $status: $(cat "$output")"
    [[ ! -e "$tree/fast-runtime-v1/old" ]] || fail "old entries are removed before the build, as the header says"
}
case_one_entry() {
    new_tree one; seed STUB_ONE_ENTRY=1
    [[ $status == 1 && $(lines 'expected two entries' "$output") == 1 ]] || fail "exit $status: $(cat "$output")"
}
case_other_host_skips() {
    new_tree skip; keep "$tree/fast-runtime-v1"; mkdir -p "$case_directory/path"
    printf '#!/usr/bin/env bash\n[[ ${1:-} == -s ]] && echo Darwin || echo arm64\n' > "$case_directory/path/uname"
    chmod +x "$case_directory/path/uname"
    seed PATH="$case_directory/path:$PATH"
    [[ $status == 0 && ! -s $log ]] || fail "exit $status, or the compiler ran"
    kept "$tree/fast-runtime-v1"
}

if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
    cases='missing_directory old_entries_replaced link_inside_is_not_followed inherited_other_sysroot
        inherited_same_tree_spelled_with_dots inherited_same_tree_through_a_link inherited_stdlib_is_unset directory_is_a_link
        directory_is_a_dangling_link directory_is_a_file no_stdlib no_runtime no_compiler_entry failed_build one_entry
        other_host_skips'
else
    cases=other_host_skips
fi
failures=0
for name in $cases; do
    # A subshell per case: `fail` ends the case. errexit is off inside an `if` condition, so every check uses `|| fail`.
    if ( "case_$name" ); then echo "  ok   $name"; else echo "  FAIL $name"; failures=$((failures + 1)); fi
done
[[ $failures == 0 ]] || { echo "seed-fast-runtime root: $failures case(s) failed" >&2; exit 1; }
echo 'seed-fast-runtime root: only this tree is seeded, and nothing is removed before every check passes'
