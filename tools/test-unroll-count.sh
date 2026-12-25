#!/usr/bin/env bash
# `@unroll(n)` takes one number and then `)`. Spaces and comments (also over several lines) are allowed around the
# count. A line end before the count, and any other text after it, is E_PARSE_UNROLL_COUNT. After the count, a line end
# outside comments and strings, or the end of the file, before `)` is E_PARSE_EXPECTED_TOKEN.
# Needs bash 3.2 or later (run with 3.2.57 and 5.3).
#
# Each form is built four ways: fast, release (no --fast), and as `#f()` with ABLA_COMPILE_EVAL=interp and =jit. These
# are settings: the test doesn't show which engine ran, and a refused form stops at parsing, before either. In each way:
# - the form alone: a valid form's build prints nothing and its program exits as listed; a refused form's build exits 1
#   and its log is exactly the listed errors, `CODE@OFFSET`, each once per listing, each in the form's own file, and
#   the closing summary with that count. Any other line in the log fails the form. `@end` is the written file's size.
#   `@body` is the opening `{` of f. If recovery skips the closing brace or the file ends inside f, the missing
#   `}` points back there. A missing `)` of @unroll still points at the line end or EOF.
# - with a later parse error after it: reported, at its two places, beside the form's own errors.
# - with a later type error after it: reported at its place for a valid form; for a refused form only the errors listed.
# Marks: `§` the first extra token, `¶` and `‡` the later parse error's places, `¤` the later type error's place.
# For thirteen refused forms the later parse error is not reported; their errors are listed exactly instead:
# - three leave a string or comment open to the end of the file: their end-of-file errors are checked at the new end,
#   and closed strings and comments are the controls that do report it;
# - six leave a `)` over. After the statement-separator error, the parser's skip starts on it, its parenthesis depth
#   goes below zero and it runs to the end of the file: five with a `)` left over or on a later line, and one with
#   a line end before the count and the `)` after it;
# - in four the file ends after the count, so an added declaration is read where the loop belongs. The parse
#   trailer's bad line is inside the text the recovery skips. Only later errors go unreported: each of these ten
#   forms already has errors, and no refused form reports the later type error.
# `fmt` keeps a valid form's annotation, count and comments (whitespace aside), is stable and leaves the program's
# result; it refuses a refused form with status 2, the same errors, and leaves the file as it was.
# `--report` (first argument) prints the results without checking them. UNROLL_COUNT_ONLY="name ..." runs only those
# cases; a filtered run says so and never claims the whole test.
# Cases run in workers, each in its own folder: 2 at once under the suite, else one per CPU up to 8
# (UNROLL_COUNT_JOBS=N sets it). Their output comes in the cases' order; a worker that ends early fails the test.
set -euo pipefail
set -f
report=0
[[ ${1:-} != --report ]] || { report=1; shift; }
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
mkdir -p build
out=$(mktemp -d "$root/build/unroll-count.XXXXXX")
trap 'wait; rm -rf "$out"' EXIT
export LC_ALL=C
only=${UNROLL_COUNT_ONLY:-}
matched=' '
ran=0
failures=0
waited=0
workers=${UNROLL_COUNT_JOBS:-}
if [[ -z $workers && -n ${ABLA_SUITE_JOBS:-} ]]; then
    workers=2
elif [[ -z $workers ]]; then
    workers=$(nproc 2> /dev/null || echo 2)
    ((workers <= 8)) || workers=8
fi
[[ $workers =~ ^[1-9][0-9]*$ ]] || { echo "unroll count: UNROLL_COUNT_JOBS must be a positive number" >&2; exit 2; }
fail_case() { echo "unroll count: $1" >&2; failures=$((failures + 1)); }
selected() { # NAME: whether the case runs
    [[ -z $only || " $only " == *" $1 "* ]] || return 1
    matched="$matched$1 "
    ran=$((ran + 1))
}
# collect: waits for the oldest running case, prints its output and adds its failures.
collect() {
    waited=$((waited + 1))
    local dir=$out/case-$waited status=0
    wait "${pids[waited]}" || status=$?
    cat "$dir/stdout"
    cat "$dir/stderr" >&2
    if [[ $status != 0 || ! -s $dir/failures ]]; then
        fail_case "case $waited: its worker ended early (status $status)"
    else
        failures=$((failures + $(cat "$dir/failures")))
    fi
}
# in_worker FUNCTION NAME ...: if NAME is selected, runs FUNCTION NAME ... in a worker, in a folder of its own.
pids=()
in_worker() {
    selected "$2" || return 0
    while ((ran - 1 - waited >= workers)); do collect; done
    local dir=$out/case-$ran
    mkdir "$dir"
    (
        out=$dir
        failures=0
        "$@"
        echo "$failures" > "$dir/failures"
    ) > "$dir/stdout" 2> "$dir/stderr" &
    pids[ran]=$!
}

# source_of LOOP ANNOTATION CALL: f's loop adds 1 seven times under the annotation. `inline-` loops start on the
# annotation's own line. The `end` kind has nothing after the annotation: no loop, no `}`, no `main`.
source_of() {
    local loop=$1 annotation=$2 call=$3 kind=${1#inline-} body
    case $kind in
        end) printf 'fun f(): int {\n    var total = 0\n    var i = 0\n%s' "$annotation"; return 0 ;;
        for) body='for (i in 0 until 7) { total += 1 }' ;;
        range) body='for (i in 0 .. 6) { total += 1 }' ;;
        labeled) body='outer@ for (i in 0 until 7) { total += 1 }' ;;
        blank-lines) body='

    for (i in 0 until 7) { total += 1 }' ;;
        while) body='while (i < 7) {
        total += 1
        i += 1
    }' ;;
        do) body='do {
        total += 1
        i += 1
    } while (i < 7)' ;;
        labeled-while) body='outer@ while (i < 7) {
        total += 1
        i += 1
    }' ;;
        labeled-do) body='outer@ do {
        total += 1
        i += 1
    } while (i < 7)' ;;
        *) echo "unroll count: unknown loop kind $kind" >&2; exit 1 ;;
    esac
    local joined="$annotation
    $body"
    [[ $loop != inline-* ]] || joined="$annotation $body"
    printf 'fun f(): int {\n    var total = 0\n    var i = 0\n%s\n    return total\n}\nfun main: int = %s' "$joined" "$call"
}
# write FILE LOOP ANNOTATION CALL ENDING [TRAILER]: ENDING is lf, crlf or none (no final line end). Also sets the
# marks' byte offsets and at_end, the file's size.
write() {
    local text clean mark before offset
    text=$(source_of "$2" "$3" "$4"; printf .)
    text=${text%.}
    [[ -z ${6:-} ]] || text="$text
$6"
    [[ $5 == none && -z ${6:-} ]] || text="$text
"
    at_extra=-1 at_equal=-1 at_one=-1 at_type=-1
    [[ $5 != crlf ]] || text=${text//$'\n'/$'\r\n'}
    for mark in '§' '¶' '‡' '¤'; do
        [[ $text == *"$mark"* ]] || continue
        before=${text%%"$mark"*}
        before=${before//§/}
        before=${before//¶/}
        before=${before//‡/}
        before=${before//¤/}
        offset=${#before}
        case $mark in '§') at_extra=$offset ;; '¶') at_equal=$offset ;; '‡') at_one=$offset ;; '¤') at_type=$offset ;; esac
    done
    clean=${text//§/}
    clean=${clean//¶/}
    clean=${clean//‡/}
    clean=${clean//¤/}
    printf '%s' "$clean" > "$1"
    before=${clean%%"{"*}
    at_body=${#before}
    at_end=$(($(wc -c < "$1")))
}
# errors LOG FILE KIND: the log's errors as sorted CODE@OFFSET (CODE@none without a source line), then
# `unexpected-log-lines:N` if any line is not part of a diagnostic of FILE. The lines themselves are never printed.
# KIND `build` ends with the compiler's summary, which must count the errors; KIND `fmt` starts with E_FORMAT, which
# quotes the first error.
errors() {
    awk -v file="$2" -v kind="$3" '
        function flush() { if (pending != "") print pending "@none"; pending = "" }
        function ends(text, tail) { return length(text) >= length(tail) && substr(text, length(text) - length(tail) + 1) == tail }
        function own(path) { return kind == "fmt" ? path == "<memory>" : (path == file || ends(path, "/" file)) }
        kind == "fmt" && NR == 1 && /^error\[E_FORMAT\]: .*: input has syntax errors: error\[E_[A-Z_]+\]: / {
            sub(/^.*: input has syntax errors: /, ""); heading = 1 }
        /^error\[E_[A-Z_]+\]: / { flush(); if (summaries) bad++; pending = $0; sub(/^error\[/, "", pending); sub(/\].*/, "", pending)
            count++; open = 1; next }
        pending != "" && /^source\[[a-z]+\]:.*:[0-9]+:[0-9]+$/ {
            n = split($0, part, ":"); path = $0; sub(/^source\[[a-z]+\]:/, "", path); sub(/:[0-9]+:[0-9]+$/, "", path)
            if (!own(path)) bad++
            print pending "@" part[n - 1]; pending = ""; next }
        open && /^  --> .*:[0-9]+:[0-9]+$/ { path = $0; sub(/^  --> /, "", path); sub(/:[0-9]+:[0-9]+$/, "", path)
            if (!own(path)) bad++; next }
        open && /^help: / { next }
        kind == "build" && /^LLVM compilation failed: [0-9]+ parser, [0-9]+ extension, [0-9]+ semantic, [0-9]+ IR, [0-9]+ total error\(s\)$/ {
            flush(); open = 0; summaries++; total = $(NF - 2); last = NR; next }
        kind == "fmt" && $0 == "" { flush(); open = 0; blank++; last = NR; next }
        { bad++ }
        END { flush()
            if (kind == "build" && (summaries != 1 || last != NR || total != count)) bad++
            if (kind == "fmt" && (!heading || blank > 1 || (blank == 1 && last != NR))) bad++
            if (bad) print "unexpected-log-lines:" bad }' "$1" | sort | tr '\n' ' ' | sed 's/ $//'
}
# outcome FILE MODE [NAME]: "exit N" from the program, when the build printed nothing and so did the program; the build's
# errors when it exits 1 (NAME: the file its errors must name); or "build status N" for any other build result.
outcome() {
    local file=$1 mode=$2 name=${3:-} flags="--fast" eval_mode="" status=0
    [[ -n $name ]] || name=${file##*/}
    case $mode in release) flags="" ;; interp | jit) eval_mode=$mode ;; esac
    rm -f "$out/program"
    # shellcheck disable=SC2086
    # In $out: a `declare` block emits its program beside the build.
    (cd "$out" && env ${eval_mode:+ABLA_COMPILE_EVAL=$eval_mode} "$compiler" --diagnostic-format=legacy build "$file" -o "$out/program" $flags --no-cache) \
        > "$out/build.log" 2>&1 || status=$?
    if [[ $status == 0 ]]; then
        local ran_status=0
        "$out/program" > "$out/run.log" 2>&1 || ran_status=$?
        local extra=""
        [[ ! -s $out/build.log ]] || extra=" with build output"
        [[ ! -s $out/run.log ]] || extra="$extra with program output"
        echo "exit $ran_status$extra"
    elif [[ $status == 1 ]]; then
        errors "$out/build.log" "$name" build
        echo
    else
        echo "build status $status"
    fi
}
# expected LIST: an exit status as it is; an error list with the marks' offsets filled in, sorted.
expected() {
    local list=$1
    [[ $list != exit* ]] || { echo "$list"; return 0; }
    list=${list//@§/@$at_extra}
    list=${list//@¶/@$at_equal}
    list=${list//@‡/@$at_one}
    list=${list//@¤/@$at_type}
    list=${list//@body/@$at_body}
    list=${list//@end/@$at_end}
    # shellcheck disable=SC2086
    printf '%s\n' $list | sort | tr '\n' ' ' | sed 's/ $//'
    echo
}
squeeze() { tr -d ' \t\r\n' < "$1"; }
# check WHAT FILE MODE LIST: builds and compares; sets got.
check() {
    local want
    want=$(expected "$4")
    got=$(outcome "$2" "$3")
    [[ $report == 1 || $got == "$want" ]] || fail_case "$1 ($3): got '$got', expected '$want'"
}
# form NAME LOOP ANNOTATION OWN [ENDING [PARSE [TYPE]]]: OWN is "exit N" or the form's errors. PARSE and TYPE are the
# errors with the later parse or type error added, `-` for the default. Default PARSE: OWN (a refused form's) and the
# later error's two. Default TYPE: E_SEMANTIC at its place for a valid form, OWN for a refused one.
form() { in_worker form_case "$@"; }
form_case() {
    local name=$1 loop=$2 annotation=$3 own=$4 ending=${5:-lf} parse=${6:--} type=${7:--} mode call got file
    local later_errors='E_PARSE_EXPECTED_TOKEN@¶ E_PARSE_STATEMENT_SEPARATOR@‡'
    if [[ $parse == - ]]; then
        parse=$later_errors
        [[ $own == exit* ]] || parse="$own $later_errors"
    fi
    if [[ $type == - ]]; then
        type=$own
        [[ $own != exit* ]] || type='E_SEMANTIC@¤'
    fi
    if [[ $loop == inline-* ]]; then
        write "$out/inline.ab" "$loop" "$annotation" 'f()' "$ending"
        grep -E '@unroll(\([^()]*\))? +(outer@ )?(for|while|do) ' "$out/inline.ab" > /dev/null ||
            fail_case "$name: the loop is not on the annotation's line"
    fi
    file=$out/main.ab
    local line="$name"
    for mode in fast release interp jit; do
        call='f()'
        [[ $mode == fast || $mode == release ]] || call='#f()'
        write "$file" "$loop" "$annotation" "$call" "$ending"
        check "$name" "$file" "$mode" "$own"
        line="$line | $mode: $got (end $at_end)"
        write "$file" "$loop" "$annotation" "$call" "$ending" 'fun later(): int { val ¶= ‡1 }'
        check "$name with a later parse error" "$file" "$mode" "$parse"
        line="$line | later parse: $got (end $at_end, ¶ $at_equal, ‡ $at_one)"
        write "$file" "$loop" "$annotation" "$call" "$ending" 'fun later(): int = ¤"text"'
        check "$name with a later type error" "$file" "$mode" "$type"
        line="$line | later type: $got (end $at_end, ¤ $at_type)"
    done
    local formatted="" fmt_status=0
    write "$file" "$loop" "$annotation" 'f()' "$ending"
    cp "$file" "$out/fmt.ab"
    "$compiler" fmt "$out/fmt.ab" > "$out/fmt.log" 2>&1 || fmt_status=$?
    if [[ $own == exit* ]]; then
        cp "$out/fmt.ab" "$out/fmt-once.ab"
        local again=0 kept
        [[ ! -s $out/fmt.log ]] || formatted=" printed output"
        "$compiler" fmt "$out/fmt.ab" > "$out/fmt.log" 2>&1 || again=$?
        [[ ! -s $out/fmt.log ]] || formatted="$formatted printed output"
        formatted="fmt: status $fmt_status/$again$formatted"
        cmp -s "$out/fmt.ab" "$out/fmt-once.ab" || formatted="$formatted not idempotent"
        kept=${annotation//§/}
        printf '%s' "$kept" > "$out/kept.txt"
        [[ $(squeeze "$out/fmt-once.ab") == *"$(squeeze "$out/kept.txt")"* ]] || formatted="$formatted lost the annotation, count or a comment"
        got=$(outcome "$out/fmt-once.ab" fast)
        [[ $got == "$own" ]] || formatted="$formatted formatted program: $got"
        [[ $report == 1 || $formatted == "fmt: status 0/0" ]] || fail_case "$name: $formatted"
    else
        formatted="fmt: status $fmt_status"
        cmp -s "$file" "$out/fmt.ab" || formatted="$formatted CHANGED THE FILE"
        local want
        want=$(expected "$own")
        got=$(errors "$out/fmt.log" fmt.ab fmt)
        [[ $got == "$want" ]] || formatted="$formatted errors: $got"
        [[ $report == 1 || $formatted == "fmt: status 2" ]] || fail_case "$name: $formatted (expected errors: $want)"
    fi
    [[ $report == 0 ]] || echo "$line | $formatted"
}
# carries NAME ANNOTATION COUNT: g and f each have a loop; only f's, which adds 7411, is under ANNOTATION. The emitted
# IR must ask for COUNT on that loop's branches only, and without the annotation must not have it at all.
carries() { in_worker carries_case "$@"; }
carries_case() {
    local with status=0 got
    for with in yes no; do
        local annotation=$2
        [[ $with == yes ]] || annotation=''
        printf 'fun g(): int {\n    var other = 0\n    for (i in 0 until 7) { other += 5237 }\n    return other\n}\nfun f(): int {\n    var total = 0\n%s\n    for (i in 0 until 7) { total += 7411 }\n    return total\n}\nfun main: int = f() + g()\n' "$annotation" > "$out/ir-$with.ab"
        "$compiler" --emit-llvm "$out/ir-$with.ab" > "$out/ir-$with.ll" 2> "$out/ir.err" || status=$?
        [[ ! -s $out/ir.err ]] || status="$status with errors printed"
    done
    # For each function with a branch carrying the count's loop metadata: which of the two constants it holds.
    got=$(awk -v count="$3" '
        /^define / { fn++; next }
        /add i64 .*, 7411$/ { annotated[fn] = 1 }
        /add i64 .*, 5237$/ { other[fn] = 1 }
        /!llvm\.loop ![0-9]+/ { id = $0; sub(/^.*!llvm\.loop /, "", id); sub(/[^!0-9].*$/, "", id); branch[++b] = fn; loop_of[b] = id }
        /^![0-9]+ = !\{!"llvm\.loop\.unroll\.count", i32 [0-9]+\}$/ { nodes++; if ($NF == count "}") node = $1 }
        /^![0-9]+ = distinct !\{/ { body[$1] = $0 }
        END { for (i = 1; i <= b; i++) {
                  text = body[loop_of[i]]
                  if (node != "" && (index(text, " " node ",") || index(text, " " node "}"))) {
                      if (annotated[branch[i]] && !other[branch[i]]) mine++; else elsewhere++ } }
              printf "count nodes %d, on the annotated loop %s, elsewhere %d", nodes, (mine ? "yes" : "no"), elsewhere }' "$out/ir-yes.ll")
    local without=0
    without=$(grep -c -F 'llvm.loop.unroll.count' "$out/ir-no.ll" || true)
    got="status $status, $got, without the annotation $without"
    [[ $report == 0 ]] || { echo "$1 | $got"; return 0; }
    [[ $got == "status 0, count nodes 1, on the annotated loop yes, elsewhere 0, without the annotation 0" ]] ||
        fail_case "$1: $got"
}
# generated NAME ROUTE ANNOTATION EXPECTED: compile-time code that supplies a loop under ANNOTATION, by one documented
# route (compile-time.md and compiler-api.md): a replaced function body; a generated module, from a transform or as a
# literal action; a `declare { ... }` block, whose emitted program is the one run. Each in all four ways.
generated() { in_worker generated_case "$@"; }
generated_case() {
    local route=$2 annotation=$3 want=$4 mode got name=generated.ab line=$1
    local body="{\\n    var total = 0\\n    $annotation\\n    for (i in 0 until 7) { total += 1 }\\n    return total\\n}"
    case $route in
        replaced-body)
            printf 'import "abla/compiler"\nfun f(): int = 1\ncompile fun swap(): void {\n    compiler.replaceFunctionBody(compiler.findFunction("f"), "%s")\n    return\n}\n#compiler.transform(swap)\nfun main: int = f()\n' "$body" > "$out/generated.ab" ;;
        module-from-transform)
            printf 'import "abla/compiler"\ncompile fun configure(): void {\n    compiler.generateModule("answer", "fun generatedAnswer(): int %s\\n")\n    return\n}\n#compiler.transform(configure)\nfun main: int = generatedAnswer()\n' "$body" > "$out/generated.ab" ;;
        module-action)
            printf 'import "abla/compiler"\n#compilerGenerateModule("answer", "fun generatedAnswer(): int %s\\n")\nfun main: int = generatedAnswer()\n' "$body" > "$out/generated.ab" ;;
        declare-block)
            printf 'import "abla/compiler"\ncompile fun buildTool(): void {\n    val tool = compiler.newModule("answer-tool")\n    tool.declare {\n        fun main: int {\n            var total = 0\n            %s\n            for (i in 0 until 7) { total += 1 }\n            return total\n        }\n    }\n    tool.emit("tool-out")\n    return\n}\n#buildTool()\nfun main: int = 0\n' "${annotation//§/}" > "$out/generated.ab"
            if [[ $annotation == *§* ]]; then
                local before
                before=$(printf 'import "abla/compiler"\ncompile fun buildTool(): void {\n    val tool = compiler.newModule("answer-tool")\n    tool.declare {\n        fun main: int {\n            var total = 0\n            %s' "${annotation%%§*}")
                want=${want//@§/@${#before}}
            fi ;;
        *) echo "unroll count: unknown route $route" >&2; exit 1 ;;
    esac
    [[ $route != module-* ]] || name='<generated:answer>'
    for mode in fast release interp jit; do
        rm -f "$out/tool-out"
        got=$(outcome "$out/generated.ab" "$mode" "$name")
        if [[ $route == declare-block && $got == "exit 0" ]]; then
            local tool=0
            if [[ -x $out/tool-out ]]; then
                "$out/tool-out" > "$out/run.log" 2>&1 || tool=$?
                got="exit $tool"
            else
                got="no emitted program"
            fi
        fi
        line="$line | $mode: $got"
        [[ $report == 1 || $got == "$want" ]] || fail_case "$1 ($mode): got '$got', expected '$want'"
    done
    [[ $report == 0 ]] || echo "$line"
}

# The expected results.
TAB=$'\t'
# Valid: every loop kind, labels, the loop on the annotation's line, bare `@unroll`, spaces, tabs and comments (plain,
# `/** */`, nested, multi-line, `//` after `)`), with LF and CRLF; a statement on its own line still runs.
form plain for '    @unroll(4)' 'exit 7'
form bare for '    @unroll' 'exit 7'
form bare-labeled labeled '    @unroll' 'exit 7'
form bare-range range '    @unroll' 'exit 7'
form bare-inline inline-for '    @unroll' 'exit 7'
form bare-inline-labeled inline-labeled '    @unroll' 'exit 7'
form bare-crlf for '    @unroll' 'exit 7' crlf
form bare-comment for '    @unroll /* c */' 'exit 7'
form labeled-do labeled-do '    @unroll(2)' 'exit 7'
form blank-lines blank-lines '    @unroll(2)' 'exit 7'
form no-annotation for '' 'exit 7'
form spaces for '    @unroll(  4  )' 'exit 7'
form tabs for "    @unroll(${TAB}4${TAB})" 'exit 7'
form comment-after for '    @unroll(4 /* c */)' 'exit 7'
form comment-before for '    @unroll(/* c */ 4)' 'exit 7'
form doc-comment-after for '    @unroll(4 /** after */)' 'exit 7'
form doc-comment-before for '    @unroll(/** before */ 4)' 'exit 7'
form doc-comment-both for '    @unroll(/** before */ 4 /** after */)' 'exit 7'
form doc-comment-multi-line for '    @unroll(4 /**
     * total += 100
     */)' 'exit 7'
form nested-comment for '    @unroll(4 /* a /* b */ c */)' 'exit 7'
form comment-multi-line for '    @unroll(4 /*
    total += 100
    */)' 'exit 7'
form line-comment-after-close for '    @unroll(4) // c' 'exit 7'
form one for '    @unroll(1)' 'exit 7'
form largest for '    @unroll(9999)' 'exit 7'
form while-loop while '    @unroll(2)' 'exit 7'
form do-loop do '    @unroll(3)' 'exit 7'
form labeled-for labeled '    @unroll(2)' 'exit 7'
form labeled-while labeled-while '    @unroll(2)' 'exit 7'
form inline-for inline-for '    @unroll(2)' 'exit 7'
form inline-while inline-while '    @unroll(2)' 'exit 7'
form inline-do inline-do '    @unroll(2)' 'exit 7'
form inline-labeled inline-labeled '    @unroll(2)' 'exit 7'
form comment-then-loop for '    @unroll(2) /* then the loop */' 'exit 7'
form crlf for '    @unroll(4)' 'exit 7' crlf
form crlf-comment for '    @unroll(4 /* c */)' 'exit 7' crlf
form crlf-doc-comment for '    @unroll(/** before */ 4 /** after */)' 'exit 7' crlf
form crlf-comment-multi-line for '    @unroll(4 /*
    total += 100
    */)' 'exit 7' crlf
form kept-statement for '    total += 100
    @unroll(4)' 'exit 107'
form kept-statement-crlf for '    total += 100
    @unroll(4)' 'exit 107' crlf

# Refused: extra text after a valid count gets one error, at its first token.
ONE='E_PARSE_UNROLL_COUNT@§'
form plus for '    @unroll(4 §+ 5)' "$ONE"
form comma for '    @unroll(4§, 5)' "$ONE"
form word for '    @unroll(4 §junk)' "$ONE"
form statement for '    @unroll(4 §total += 100)' "$ONE"
form bracket for '    @unroll(4 §[5])' "$ONE"
form open-paren for '    @unroll(4 §()' "$ONE"
form open-bracket for '    @unroll(4 §[)' "$ONE"
form open-brace for '    @unroll(4 §{)' "$ONE"
form close-bracket for '    @unroll(4 §])' "$ONE"
form close-brace for '    @unroll(4 §})' "$ONE"
form second-number for '    @unroll(4 §5)' "$ONE"
form string for '    @unroll(4 §"x")' "$ONE"
form paren-in-string for '    @unroll(4 §")")' "$ONE"
form interpolation for '    @unroll(4 §"${total}")' "$ONE"
form string-across-lines for '    @unroll(4 §"x
    total += 100
    ")' "$ONE"
form string-opens-here for '    @unroll(4 §"
    total += 100
    ")' "$ONE"
form raw-across-lines for '    @unroll(4 §"""
    total += 100
    """)' "$ONE"
form comment-then-word for '    @unroll(4 /* c */ §junk)' "$ONE"
form doc-comment-then-word for '    @unroll(4 /** c */ §junk)' "$ONE"
form crlf-word for '    @unroll(4 §junk)' "$ONE" crlf
form crlf-string-across-lines for '    @unroll(4 §"x
    total += 100
    ")' "$ONE" crlf
form while-word while '    @unroll(2 §junk)' "$ONE"
form do-word do '    @unroll(2 §junk)' "$ONE"
form labeled-word labeled '    @unroll(2 §junk)' "$ONE"
form labeled-while-word labeled-while '    @unroll(2 §junk)' "$ONE"
form inline-word inline-for '    @unroll(2 §junk)' "$ONE"

# Not a count: one error, at that token, also when text follows it.
form not-a-number for '    @unroll(§junk)' "$ONE"
form empty for '    @unroll(§)' "$ONE"
form zero for '    @unroll(§0)' "$ONE"
form zero-then-word for '    @unroll(§0 junk)' "$ONE"
form leading-zero for '    @unroll(§04)' "$ONE"
form too-large for '    @unroll(§10000)' "$ONE"
form negative for '    @unroll(§-4)' "$ONE"
form decimal for '    @unroll(§4.0)' "$ONE"
form hexadecimal for '    @unroll(§0x4)' "$ONE"
form underscore for '    @unroll(§1_0)' "$ONE"

# No `)` before the line end, and unbalanced or unclosed text. Where the count is followed by extra text, its error is at
# that token; offsets given as numbers are in the annotation or the loop.
form missing-close for '    @unroll(4' 'E_PARSE_EXPECTED_TOKEN@60'
form missing-close-junk for '    @unroll(4 §junk' "$ONE E_PARSE_EXPECTED_TOKEN@65"

# Five forms whose later parse error is not reported: a `)` is left over, and the skip from it runs to the end.
NESTED="$ONE E_PARSE_EXPRESSION@64 E_PARSE_STATEMENT_SEPARATOR@64 E_PARSE_UNROLL_TARGET@64 E_PARSE_EXPECTED_TOKEN@body"
form nested-parens for '    @unroll(4 §(5))' "$NESTED" lf "$NESTED"
CALL="$ONE E_PARSE_EXPRESSION@65 E_PARSE_STATEMENT_SEPARATOR@65 E_PARSE_UNROLL_TARGET@65 E_PARSE_EXPECTED_TOKEN@body"
form nested-call for '    @unroll(4 §f(5))' "$CALL" lf "$CALL"
LOST='E_PARSE_EXPECTED_TOKEN@65 E_PARSE_EXPRESSION@70 E_PARSE_STATEMENT_SEPARATOR@70 E_PARSE_UNROLL_TARGET@70 E_PARSE_EXPECTED_TOKEN@body'
form missing-close-comment for '    @unroll(4 // c
    )' "$LOST" lf "$LOST"
NEXT='E_PARSE_EXPECTED_TOKEN@60 E_PARSE_EXPRESSION@65 E_PARSE_STATEMENT_SEPARATOR@65 E_PARSE_UNROLL_TARGET@65 E_PARSE_EXPECTED_TOKEN@body'
form close-next-line for '    @unroll(4
    )' "$NEXT" lf "$NEXT"
form word-then-close-next-line for '    @unroll(4 §junk
    )' "$ONE $LOST" lf "$ONE $LOST"

# A string or comment left open to the end of the file takes in anything added later: its end-of-file errors move to the
# new end. The closed forms (string, raw-closed, comment-after and the other comments) report the later error.
form raw-closed for '    @unroll(4 §"""x""")' "$ONE"
OPEN="$ONE E_PARSE_EXPECTED_TOKEN@end E_PARSE_EXPECTED_TOKEN@body E_PARSE_EXPRESSION@end E_PARSE_UNROLL_TARGET@end"
form eof-string for '    @unroll(4 §"x' "$OPEN" lf "$OPEN"
form eof-raw for '    @unroll(4 §"""x' "$OPEN" lf "$OPEN"
COMMENT='E_PARSE_EXPECTED_TOKEN@61 E_PARSE_UNTERMINATED_COMMENT@61 E_PARSE_EXPECTED_TOKEN@body E_PARSE_EXPRESSION@end E_PARSE_UNROLL_TARGET@end'
form eof-comment for '    @unroll(4 /*' "$COMMENT" lf "$COMMENT"

# The file ends after the count: no `)`, no loop, no closing `}`. A declaration added after it follows on the next
# line. Recovery consumes the parse trailer's `}` as the end of f. The type trailer has no brace, so the
# missing `}` is still reported at the opening brace of f.
ENDS='E_PARSE_EXPECTED_TOKEN@60 E_PARSE_EXPECTED_TOKEN@body E_PARSE_EXPRESSION@end E_PARSE_UNROLL_TARGET@end'
ADDED='E_PARSE_EXPECTED_TOKEN@60 E_PARSE_EXPRESSION@61 E_PARSE_STATEMENT_SEPARATOR@65 E_PARSE_UNROLL_TARGET@61'
form end-after-count end '    @unroll(4' "$ENDS" none "$ADDED" "$ADDED E_PARSE_EXPECTED_TOKEN@body"
form end-after-count-line end '    @unroll(4' "$ENDS" lf "$ADDED" "$ADDED E_PARSE_EXPECTED_TOKEN@body"
CRLF_ENDS='E_PARSE_EXPECTED_TOKEN@63 E_PARSE_EXPECTED_TOKEN@body E_PARSE_EXPRESSION@end E_PARSE_UNROLL_TARGET@end'
CRLF_ADDED='E_PARSE_EXPECTED_TOKEN@63 E_PARSE_EXPRESSION@65 E_PARSE_STATEMENT_SEPARATOR@69 E_PARSE_UNROLL_TARGET@65'
form end-after-count-crlf end '    @unroll(4' "$CRLF_ENDS" crlf "$CRLF_ADDED" "$CRLF_ADDED E_PARSE_EXPECTED_TOKEN@body"
NOTE_ENDS='E_PARSE_EXPECTED_TOKEN@68 E_PARSE_EXPECTED_TOKEN@body E_PARSE_EXPRESSION@end E_PARSE_UNROLL_TARGET@end'
NOTE_ADDED='E_PARSE_EXPECTED_TOKEN@68 E_PARSE_EXPRESSION@69 E_PARSE_STATEMENT_SEPARATOR@73 E_PARSE_UNROLL_TARGET@69'
form end-after-count-comment end '    @unroll(4 /* c */' "$NOTE_ENDS" none "$NOTE_ADDED" "$NOTE_ADDED E_PARSE_EXPECTED_TOKEN@body"
# Before the count: a word, or a comment over two lines. After such a comment: a word.
form word-before-count for '    @unroll(§junk 4)' "$ONE"
# A line end before the count is not a space: the count is refused there. With the `)` on the later line, the later
# parse error is not reported either: the skip from that `)` runs to the end.
BEFORE='E_PARSE_UNROLL_COUNT@59 E_PARSE_EXPECTED_TOKEN@59 E_PARSE_STATEMENT_SEPARATOR@65 E_PARSE_UNROLL_TARGET@64 E_PARSE_EXPECTED_TOKEN@body'
form line-end-before-count for '    @unroll(
    4)' "$BEFORE" lf "$BEFORE"
form comment-multi-line-before for '    @unroll(/*
    */ 4)' 'exit 7'
form word-after-comment-multi-line for '    @unroll(4 /*
    */ §junk)' "$ONE"

# The count in the emitted IR belongs to the annotated loop: see `carries`.
carries carries-plain '    @unroll(6173)' 6173
carries carries-spaces '    @unroll(  6173  )' 6173
carries carries-comment '    @unroll(/* c */ 6173)' 6173
carries carries-doc-comment '    @unroll(/** before */ 6173 /** after */)' 6173
carries carries-nested-comment '    @unroll(6173 /* a /* b */ c */)' 6173
carries carries-comment-multi-line '    @unroll(6173 /*
    total += 100
    */)' 6173

# Compile-time code that supplies a loop's text, by the routes the docs name with an example. A replaced body that does
# not parse is the transform's own error, at the `#compiler.transform` that asked; a generated module's error is at its offset in the
# module's text; a `declare` block's is at its place in this file. Not covered: modules built by a subparser finalizer
# or GeneratedModuleBuilder, members given to addConformance, and subparser output.
for_extra='@unroll(4 §total += 100)'
generated replaced-body-valid replaced-body '@unroll(4)' 'exit 7'
generated replaced-body-extra replaced-body '@unroll(4 total += 100)' 'E_COMPILER_TRANSFORM_BODY@257'
generated module-from-transform-valid module-from-transform '@unroll(4)' 'exit 7'
generated module-from-transform-extra module-from-transform '@unroll(4 total += 100)' 'E_PARSE_UNROLL_COUNT@61'
generated module-action-valid module-action '@unroll(4)' 'exit 7'
generated module-action-extra module-action '@unroll(4 total += 100)' 'E_PARSE_UNROLL_COUNT@61'
generated declare-block-valid declare-block '@unroll(4)' 'exit 7'
generated declare-block-extra declare-block "$for_extra" 'E_PARSE_UNROLL_COUNT@§'

while ((waited < ran)); do collect; done
if [[ -n $only ]]; then
    for name in $only; do
        [[ $matched == *" $name "* ]] || fail_case "UNROLL_COUNT_ONLY names no such case: $name"
    done
fi
[[ $ran -gt 0 ]] || fail_case "no case ran"
[[ $failures == 0 ]] || { echo "unroll count: $failures failure(s)" >&2; exit 1; }
[[ $report == 0 ]] || exit 0
if [[ -n $only ]]; then
    echo "unroll count: filtered run, $ran case(s) passed (not the whole test)"
else
    echo "unroll count: all $ran cases passed"
fi
