# Read the expected omissions, the completed results and only this run's logs.
# Never replay arbitrary log text (or the command line) into the gate summary.
BEGIN { FS = "\t" }
FILENAME == ARGV[1] {
    if (/^#/ || !NF) next
    if (NF != 3 || !$2 || !$3) exit 1
    fragment[$1] = $2
    reason[$1] = $3
    next
}
FILENAME == ARGV[2] {
    if (match($4, /tools\/[a-zA-Z0-9_.-]+[.]sh/))
        script[$1] = substr($4, RSTART + 6, RLENGTH - 6)
    next
}
FNR == 1 {
    id = FILENAME
    sub(/^.*\//, "", id)
    sub(/[.]log$/, "", id)
    test = script[id]
}
function record(kind, why,    key) {
    key = kind SUBSEP why
    if (seen[key, id]++) return
    if (!count[key]++) order[++groups] = key
    cases[key] = cases[key] " " test "(" id ".log:" FNR ")"
}
{
    line = tolower($0)
    gsub(/(^|[^0-9])0 skipped|runtime-skipped 0|skipped 0([^0-9]|$)/, "", line)
    if (line !~ /(^|[^[:alnum:]_])(skip|skipped|skipping|not run)([^[:alnum:]_]|$)/) next
    # Successful assertions about skipping, rather than omitted work.
    if (test == "test-new-project.sh" && /^ablac test: skipped [0-9]+ .ab files? with abla\/test checks/) next
    if (test == "test-lexer-oddities.sh" && /a BOM is skipped/) next
    if (test == "test-siblings-tool.sh" && /a missing sibling is skipped/) next
    if (test == "test-math-v8-no-node.sh" && /skipped, and says why/) next
    if (test == "test-subparser-named-arguments.sh" && /reordered, skipped and mixed calls/) next
    if (test == "test-gc-native-skip.sh" && /^gc native skip .*: gc native skip ok/) next
    if (test == "test-gc-adaptive-pressure.sh" && /no skipped safe point/) next
    if (test in fragment && index($0, fragment[test]))
        record("expected", reason[test])
    else if (line ~ /no wine|wine (is )?not installed|wine skipped \(not installed/)
        record("WARNING: unexpected", "Wine unavailable")
    else if (/no descriptor room/)
        record("WARNING: unexpected", "no descriptor room")
    else
        record("WARNING: unexpected", "unlisted reason")
}
END {
    for (i = 1; i <= groups; ++i) {
        key = order[i]
        split(key, label, SUBSEP)
        printf "%s skips (%s, %d command%s):%s\n", label[1], label[2], count[key], count[key] == 1 ? "" : "s", cases[key]
    }
}
