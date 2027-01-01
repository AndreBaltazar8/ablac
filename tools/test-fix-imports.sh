#!/usr/bin/env bash
# `ablac fix-imports` (src/fix_imports.ab) on copies of tests/cases/fix-imports:
#   app        imports only ./mid.ab and uses println (abla/io), jsonParse (abla/json) and helper (./lib.ab, which only
#              mid.ab imports): one run adds the three imports, exits 0, and the program then builds and runs; a
#              second run adds nothing;
#   --dry-run  lists the first round's additions and changes no file;
#   ambiguous  sqrt, with a standard library that has one more module declaring it: no import, the name listed, exit 1;
#   maths      sqrt, with the library as it is: abla/math is added, not abla/math/fast or /v8, and the program builds;
#   outside    the program imports ../shared/util.ab, which uses println: a file outside the program's directory is
#              not changed, the name is listed, exit 1.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case "$compiler" in /*) ;; */*) compiler="$project_root/$compiler" ;; esac
work="$project_root/build/fix-imports"
rm -rf "$work"
mkdir -p "$work"
fail() { echo "fix-imports: $1" >&2; [[ -f ${2:-} ]] && cat "$2" >&2; exit 1; }
# The summary identifies front-end errors even in saved diagnostics. A parser
# that only counts error headings would return 0 for each of these.
cat >"$work/summary.ab" <<'AB'
import "../../src/fix_imports.ab"
fun main: int {
    for (prefix in ["LLVM compilation failed", "Build failed", "Check failed"]) {
        if (bootstrapFixImportsFrontEndErrors("$prefix: 1 parser, 2 extension, 3 semantic, 1 IR, 7 total error(s)\n") != 6) return 1
        if (bootstrapFixImportsFrontEndErrors("error[E_NO_MAIN]: missing\n$prefix: 0 parser, 0 extension, 0 semantic, 1 IR, 1 total error(s)\n") != 0) return 2
    }
    0
}
AB
"$compiler" build "$work/summary.ab" --fast -o "$work/summary" && "$work/summary" || fail "compiler summary"

fresh() { rm -rf "$work/$1"; cp -r "$project_root/tests/cases/fix-imports/$1" "$work/$1"; }
run() { # name args...: runs fix-imports, output in <name>.log, status in $status
    local name=$1
    shift
    set +e
    "$compiler" fix-imports "$@" > "$work/$name.log" 2>&1
    status=$?
    set -e
}

fresh app
run app "$work/app/main.ab"
[[ $status -eq 0 ]] || fail "app: exit $status, expected 0" "$work/app.log"
for line in 'import "./lib.ab"' 'import "abla/json"' 'import "abla/io"'; do
    grep -qxF "$line" "$work/app/main.ab" || fail "app: main.ab has no line $line" "$work/app.log"
done
grep -qxF 'fix-imports: added 3 import(s) in 1 file(s); 0 name(s) left unresolved' "$work/app.log" ||
    fail "app: the last line doesn't count 3 imports in 1 file" "$work/app.log"
"$compiler" build "$work/app/main.ab" -o "$work/app/program" --fast > "$work/app-build.log" 2>&1 ||
    fail "app: the fixed program does not build" "$work/app-build.log"
[[ $("$work/app/program") == "fixed 41" ]] || fail "app: the fixed program printed something else"
cp "$work/app/main.ab" "$work/app-after-first.ab"
run app-again "$work/app/main.ab"
[[ $status -eq 0 ]] || fail "app, second run: exit $status" "$work/app-again.log"
cmp -s "$work/app/main.ab" "$work/app-after-first.ab" || fail "app: a second run changed main.ab" "$work/app-again.log"
grep -qxF 'fix-imports: added 0 import(s) in 0 file(s); 0 name(s) left unresolved' "$work/app-again.log" ||
    fail "app: a second run counted something" "$work/app-again.log"

fresh app
run dry --dry-run "$work/app/main.ab"
grep -q 'would add import "./lib.ab"' "$work/dry.log" || fail "--dry-run: the missing import is not listed" "$work/dry.log"
diff -r "$project_root/tests/cases/fix-imports/app" "$work/app" > /dev/null || fail "--dry-run changed a file" "$work/dry.log"

# No function of the library is declared by two unrelated modules, so this copy of it gets one.
fresh ambiguous
cp -r "$project_root/stdlib" "$work/stdlib"
mkdir "$work/stdlib/abla/surveying"
printf '// public: a second sqrt\nfun sqrt(value: f64): f64 = value\n' > "$work/stdlib/abla/surveying/entry.ab"
ABLA_STDLIB="$work/stdlib" run ambiguous "$work/ambiguous/main.ab"
[[ $status -eq 1 ]] || fail "ambiguous: exit $status, expected 1" "$work/ambiguous.log"
grep -q '`sqrt` declared in several standard modules' "$work/ambiguous.log" ||
    fail "ambiguous: sqrt is not listed" "$work/ambiguous.log"
grep 'declared in several standard modules' "$work/ambiguous.log" | grep -qF abla/surveying ||
    fail "ambiguous: the other module is not listed" "$work/ambiguous.log"
cmp -s "$project_root/tests/cases/fix-imports/ambiguous/main.ab" "$work/ambiguous/main.ab" ||
    fail "ambiguous: main.ab was changed" "$work/ambiguous.log"
rm -rf "$work/stdlib"

fresh ambiguous
run maths "$work/ambiguous/main.ab"
[[ $status -eq 0 ]] || fail "maths: exit $status, expected 0" "$work/maths.log"
[[ $(grep '^import' "$work/ambiguous/main.ab") == 'import "abla/math"' ]] ||
    fail "maths: the only import added should be abla/math" "$work/maths.log"
"$compiler" build "$work/ambiguous/main.ab" -o "$work/maths" --fast > "$work/maths-build.log" 2>&1 && "$work/maths" ||
    fail "maths: the fixed program does not build and run" "$work/maths-build.log"

fresh outside
run outside "$work/outside/app/main.ab"
[[ $status -eq 1 ]] || fail "outside: exit $status, expected 1" "$work/outside.log"
diff -r "$project_root/tests/cases/fix-imports/outside/shared" "$work/outside/shared" > /dev/null ||
    fail "outside: a file outside the program's directory was changed" "$work/outside.log"
grep -q 'shared/util.ab: `println` in a file outside the project' "$work/outside.log" ||
    fail "outside: the name in the outside file is not listed" "$work/outside.log"
# Another user's directories under a shared temporary directory, named as a process id's scratch would once have been
# (abla-fix-imports-<pid>, for the next two thousand process ids), each with a report linking to a file of this user's: the
# scratch is a new private directory of a random name, so nothing is written through them.
fresh app
mkdir -p "$work/shared-tmp"
echo "kept" > "$work/victim.txt"
# The ids fix-imports may get: past the newest one by the processes the links below take (one each), the steps above
# having started many.
newest=$(sh -c 'echo $$')
first=$((newest + 2100))
names=$(seq -f "$work/shared-tmp/abla-fix-imports-%.0f" "$first" $((first + 2000)))
# shellcheck disable=SC2086
mkdir -p $names
for name in $names; do ln -s "$work/victim.txt" "$name/report-0.tsv"; done
set +e
TMPDIR="$work/shared-tmp" TMP="" TEMP="" "$compiler" fix-imports "$work/app/main.ab" --dry-run > "$work/planted.log" 2>&1
status=$?
set -e
[[ $status -eq 0 ]] || fail "planted: exit $status, expected 0" "$work/planted.log"
[[ $(cat "$work/victim.txt") == "kept" ]] || fail "planted: a file was written through another user's directory" "$work/planted.log"
leftover=$(find "$work/shared-tmp" -maxdepth 1 -name 'abla-fix-imports-????????????????????????????????' | wc -l)
[[ $leftover -eq 0 ]] || fail "planted: the private scratch directory was left behind" "$work/planted.log"
# A temporary directory given through a link (macOS's /tmp is one to /private/tmp): followed, the scratch made in it.
fresh app
mkdir -p "$work/real-tmp"
ln -s "$work/real-tmp" "$work/linked-tmp"
set +e
TMPDIR="$work/linked-tmp" TMP="" TEMP="" "$compiler" fix-imports "$work/app/main.ab" --dry-run > "$work/linked.log" 2>&1
status=$?
set -e
[[ $status -eq 0 ]] || fail "linked temporary directory: exit $status, expected 0" "$work/linked.log"

# The line planner skips a UTF-8 BOM but its byte offsets include it. Preserve
# existing line endings and the CLI's LF for newly inserted lines.
mkdir "$work/lines"
file="$work/lines/main.ab"
for bom in '' $'\xef\xbb\xbf'; do
    for eol in $'\n' $'\r\n'; do
        for kind in bare header first second one prune; do
            prefix=
            body='fun main { println("a"); println("b") }'
            insert=$'import "abla/io"\n\n'
            flags=()
            case "$kind" in
                header|second) prefix="// 🍋$eol" ;;
                one) body='fun main { println("hello") }' ;;
                prune) body='fun main: int = 0'; flags=(--prune) ;;
            esac
            case "$kind" in
                first|second|prune)
                    prefix="$prefix"'import "abla/text"'"$eol"
                    insert=$'import "abla/io"\n' ;;
            esac
            printf %s "$bom$prefix$body$eol" > "$file"
            if [[ $kind == prune ]]; then prefix=; insert=; fi
            printf %s "$bom$prefix$insert$body$eol" > "$work/expected"
            run lines "$file" "${flags[@]}"
            [[ $status == 0 ]] && cmp "$work/expected" "$file" || fail "$kind: wrong edit" "$work/lines.log"
        done
    done
done

# Even a write followed by a rollback would break the hard link.
refuse_edit() {
    cp "$file" "$work/before"
    ln "$file" "$work/original"
    run refused "$file" "$@"
    [[ $status == 1 && $file -ef $work/original ]] && cmp "$work/before" "$file" &&
        grep -qF 'edited source does not parse' "$work/refused.log" || fail "unsafe edit $*" "$work/refused.log"
    rm "$work/original"
}
# The line planner mistakes a comment for an import and inserts inside main.
printf '/*\nimport "fake" */ fun main {\n    println("x")\n}\n' > "$file"
refuse_edit
# Removing this entire line would strand the closing comment.
printf 'import "abla/text" /*\n still comment */\nfun main: int = 0\n' > "$file"
refuse_edit --prune

# The only lines written into a source file: one plain import (bootstrapFixImportsIsImportLine).
"$compiler" build tests/cases/fix-imports/import-line.ab -o "$work/import-line" --fast > "$work/import-line-build.log" 2>&1 ||
    fail "import-line: the test program does not build" "$work/import-line-build.log"
[[ $("$work/import-line") == "import lines ok" ]] || fail "import-line: $("$work/import-line")"
echo "fix-imports: a program missing project and standard imports builds after one run; sqrt gets abla/math; reruns, --dry-run, an ambiguous name and a file outside the project change nothing; nothing is written through another user's scratch directory; a linked temporary directory works; only plain import lines are written"

# Replacement needs a writable parent even when the file is writable.
if [[ $(id -u) != 0 ]]; then
    fresh app
    mkdir "$work/readonly"
    printf 'import "abla/text"\nfun main: int = 0\n' >"$work/readonly/main.ab"
    trap 'chmod u+w "$work/app" "$work/readonly"' EXIT
    chmod a-w "$work/app" "$work/readonly"
    run no-add "$work/app/main.ab"
    [[ $status == 1 ]] && grep -F 'could not write' "$work/no-add.log" | grep 'main.ab' >/dev/null &&
        ! grep -F ': added ' "$work/no-add.log" || fail "claimed to add imports" "$work/no-add.log"
    run no-prune "$work/readonly/main.ab" --prune
    [[ $status == 1 ]] && grep -F 'could not write' "$work/no-prune.log" | grep 'main.ab' >/dev/null &&
        ! grep -F ': removed import' "$work/no-prune.log" || fail "claimed to remove imports" "$work/no-prune.log"
    grep -F 'import "abla/text"' "$work/readonly/main.ab" >/dev/null
    chmod u+w "$work/app" "$work/readonly"
    trap - EXIT
fi
# The standalone report applier must also refuse a target it cannot replace.
mkdir "$work/blocked"
printf '%s\t1\t1\tfoo\tlib.ab\timport "abla/io"\n' "$work/blocked" >"$work/report.tsv"
"$compiler" build tools/fix-imports.ab --fast -o "$work/apply"
status=0
"$work/apply" "$work/report.tsv" >"$work/no-write.log" 2>&1 || status=$?
[[ $status == 1 ]] && grep -F "could not write $work/blocked" "$work/no-write.log" >/dev/null &&
    ! grep -F 'import(s) added' "$work/no-write.log" || fail "report applier claimed success" "$work/no-write.log"
