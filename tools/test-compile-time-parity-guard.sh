#!/usr/bin/env bash
# The compile-time parity set can't rot unseen (tools/test-compile-time-parity.sh; it builds nothing, so it runs in
# seconds):
#   - every case (probe or module program) has an expectation line in tests/cases/parity/expected-pass.txt for each
#     mode, interp, jit and auto (the default tier), and every line names a case: a case without one could fail
#     without anyone seeing it;
#   - every line of tests/cases/parity/negative.txt (programs whose run-time build is meant to fail, not run) names a
#     tests/cases/modules program that is still there;
#   - every standard-library module (stdlib/abla/**/entry.ab) is reached by some case, through its imports, directly or
#     not, or has a line in tests/cases/parity/uncovered-modules.txt with the reason. A line there for a module a case
#     reaches now is stale and fails, and so does a line the branch adds (against ABLA_PARITY_BASE in CI, otherwise
#     the merge base with origin/master when available): the list only shrinks, so a new module comes with a case that reaches it.
#
#   tools/test-compile-time-parity-guard.sh
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root"
expect=${PARITY_EXPECT:-tests/cases/parity/expected-pass.txt}
negative=${PARITY_NEGATIVE:-tests/cases/parity/negative.txt}
uncovered=${PARITY_UNCOVERED:-tests/cases/parity/uncovered-modules.txt}
stdlib=${PARITY_STDLIB:-stdlib}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
fail() { echo "parity guard: $*"; failed=1; }

# An empty selection must fail before xargs can start a compiler with a missing case.
cat >"$work/compiler" <<'SH'
#!/usr/bin/env bash
touch "$0.called"
exit 1
SH
chmod +x "$work/compiler"
check_empty_filter() {
    local pattern=$1
    if PARITY_FILTER="$pattern" PARITY_SET=modules PARITY_LIST_ONLY= PARITY_MODES=interp \
        PARITY_OUTPUT="$work/empty" PARITY_NEGATIVE=tests/cases/parity/negative.txt \
        tools/test-compile-time-parity.sh "$work/compiler" >"$work/log" 2>&1; then
        fail "empty filter selection succeeded: $pattern"
    fi
    grep -F "PARITY_FILTER '$pattern' selected no cases" "$work/log" >/dev/null ||
        fail "no empty selection diagnostic for $pattern"
    if [[ -n ${2:-} ]]; then
        grep -F "$2 is excluded by tests/cases/parity/negative.txt" "$work/log" >/dev/null ||
            fail "did not explain why $2 was excluded"
    elif grep -F 'excluded by' "$work/log" >/dev/null; then
        fail "reported an exclusion for an unknown case: $pattern"
    fi
    if [[ -e $work/compiler.called ]]; then
        fail "ran the compiler with an empty selection: $pattern"
        rm -f "$work/compiler.called"
    fi
}
check_empty_filter '^module/no-such-parity-case$'
check_empty_filter '^module/json-unconvertible$' module/json-unconvertible

# The cases, as the harness lists them (negative ones left out).
PARITY_FILTER= PARITY_LIST_ONLY=1 PARITY_NEGATIVE="$negative" tools/test-compile-time-parity.sh >"$work/cases"
[[ -s $work/cases ]] || { echo "parity guard: the harness lists no cases"; exit 1; }

# 1. An expectation line per case and mode, and no line for anything else.
sed 's/#.*//' "$expect" | awk '$1 != "" { print $1, $2 }' | sort >"$work/lines"
for mode in interp jit auto; do awk -v m="$mode" '{ print m, $2 }' "$work/cases"; done | sort >"$work/wanted"
while read -r line; do fail "no expectation line: $line (add \"$line [<status>]\" to $expect)"; done \
    < <(comm -23 "$work/wanted" "$work/lines")
while read -r line; do fail "$expect has a line for no case: $line"; done \
    < <(comm -13 "$work/wanted" <(sort -u "$work/lines"))
while read -r line; do fail "$expect lists twice: $line"; done < <(uniq -d "$work/lines")

# 2. The negative cases are still there.
while read -r name _; do
    [[ -f tests/cases/modules/${name#module/}.ab ]] || fail "$negative names $name, which is gone"
done < <(sed 's/#.*//' "$negative" | awk '$1 != ""')

# 3. The standard-library modules the cases reach: from each case's source (and a probe's directory), every import,
# followed through the files it names; with the runtime every program has, and abla/io, which the harness's probe
# programs import. A module is its entry.ab.
resolve() { # file spec: prints the file an import names, if it exists
    local file=$1 spec=$2 target
    case $spec in
        abla/*) target=$stdlib/$spec/entry.ab ;;
        *) target=$(dirname "$file")/$spec ;;
    esac
    [[ -f $target ]] && realpath -m "$target"
    return 0
}
pending=("$(realpath -m "$stdlib/abla/runtime/self/entry.ab")" "$(realpath -m "$stdlib/abla/io/entry.ab")")
while read -r kind _ source; do
    pending+=("$(realpath -m "$source")")
    if [[ $kind == probe && $(basename "$source") == main.ab ]]; then
        for file in "$(dirname "$source")"/*.ab; do pending+=("$(realpath -m "$file")"); done
    fi
done <"$work/cases"
declare -A seen=()
while ((${#pending[@]} > 0)); do
    file=${pending[-1]}
    unset 'pending[-1]'
    [[ -n $file && -z ${seen[$file]:-} ]] || continue
    seen[$file]=1
    # A program that names TVar or Transactional gets abla/stm without importing it (src/module.ab).
    if [[ $file != "$(realpath -m "$stdlib")"/* ]] && grep -qE '\b(TVar|Transactional)\b' "$file"; then
        pending+=("$(realpath -m "$stdlib/abla/stm/entry.ab")")
    fi
    while IFS= read -r spec; do
        target=$(resolve "$file" "$spec")
        [[ -n $target && -z ${seen[$target]:-} ]] && pending+=("$target")
    done < <(sed -n -E 's/^[[:space:]]*(export[[:space:]]+)?import[[:space:]]+"([^"]+)".*/\2/p' "$file")
done
root=$(realpath -m "$stdlib")
for file in "${!seen[@]}"; do
    [[ $file == "$root"/abla/*/entry.ab ]] || continue
    name=${file#"$root"/}
    echo "${name%/entry.ab}"
done | sort -u >"$work/reached"
find "$stdlib/abla" -name entry.ab | sed -E "s|^$stdlib/||; s|/entry.ab$||" | sort >"$work/modules"
sed 's/#.*//' "$uncovered" | awk '$1 != "" { print $1 }' | sort >"$work/exempt"
while read -r module; do
    fail "no parity case reaches $module: add a case under tests/cases/parity or tests/cases/modules that imports it (or a line \"$module <reason>\" to $uncovered)"
done < <(comm -23 "$work/modules" <(sort -u "$work/reached" "$work/exempt"))
while read -r module; do
    fail "$uncovered lists $module, which a case reaches now: remove its line"
done < <(comm -12 "$work/exempt" "$work/reached")
while read -r module; do
    fail "$uncovered lists $module, which isn't a module"
done < <(comm -13 "$work/modules" "$work/exempt")
# A shallow CI checkout need not contain origin/master. A supplied base is
# mandatory: a missing commit or file must not turn this check into a pass.
base=${ABLA_PARITY_BASE:-}
if [[ -z $base ]]; then
    base=$(git merge-base HEAD origin/master 2>/dev/null || true)
    if [[ -n $base ]] && ! git cat-file -e "$base:$uncovered" 2>/dev/null; then base=; fi
fi
if [[ -n $base ]]; then
    git show "$base:$uncovered" | sed 's/#.*//' | awk '$1 != "" { print $1 }' | sort > "$work/previous"
    comm -13 "$work/previous" "$work/exempt" > "$work/added"
    echo "parity guard: compared $uncovered with $base"
    while read -r module; do
        fail "$uncovered gains $module (the list only shrinks: a module needs a parity case that reaches it)"
    done < "$work/added"
else
    echo "parity guard: skipped comparison of $uncovered (no local baseline)"
fi

(( failed == 0 )) || exit 1
echo "parity guard: $(wc -l <"$work/cases") cases with a line for interp, jit and auto, $(grep -c . "$work/reached") of $(wc -l <"$work/modules") standard-library modules reached, $(grep -c . "$work/exempt" || true) uncovered with a reason"
