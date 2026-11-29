#!/usr/bin/env bash
# quiet-step.sh, work-folders.sh and quiet-upload-check.sh with made-up steps: a step's line is exactly the allowed one,
# every failure keeps its status, the work folders are removed in CI, and each upload rule accepts and refuses what it
# should.   tools/fuzz/test-quiet-step.sh [BASH]   (the bash that runs the scripts: the one in PATH by default)
set -euo pipefail
LC_ALL=C
export LC_ALL
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
shell=${1:-$(command -v bash)}
quiet=$root/tools/fuzz/quiet-step.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/quiet-step-test.XXXXXXXX")
started=''
cleanup() {
    [[ -z $started ]] || kill -KILL "$started" 2>/dev/null || true
    rm -rf -- "${work:?}"
}
trap cleanup EXIT
fail() { echo "quiet step test: $*" >&2; exit 1; }
marker=PLANTED-VALUE
cases=0

# step NAME EXPECTED-STATUS EXPECTED-LINE (the whole output, # for the byte count) SCRIPT
step() {
    local name=$1 expected=$2 want=$3 status=0 got own=$work/step-$1
    mkdir "$own"
    printf '%s\n' "$4" > "$own/script"
    mkdir "$work/tmp-$name"
    # (through a pipe, as in the suite)
    set +e
    TMPDIR=$work/tmp-$name FUZZ_STEP_BYTES=${bytes:-100000} FUZZ_STEP_SECONDS=${seconds:-20} "$shell" "$quiet" "$name" 7-9 \
        "$shell" "$own/script" 2> "$own/err" | cat > "$own/out"
    status=${PIPESTATUS[0]}
    set -e
    [[ $status == "$expected" ]] || fail "$name: exit $status, not $expected"
    [[ ! -s $own/err ]] || fail "$name: something was written to the errors"
    got=$(tr -d '\000' < "$own/out")
    [[ $(wc -l < "$own/out" | tr -d ' ') == 1 && $(wc -c < "$own/out" | tr -d ' ') == $((${#got} + 1)) ]] ||
        fail "$name: the output is not one plain line"
    # every field is exact, but for a count that is only digits where the line has #
    if [[ $want == *'#'* ]]; then
        local before=${want%%#*} after=${want#*#} middle
        [[ $got == "$before"*"$after" ]] || fail "$name: not the allowed line"
        middle=${got#"$before"}
        middle=${middle%"$after"}
        [[ $middle =~ ^[0-9]+$ ]] || fail "$name: the count is not a number"
    else
        [[ $got == "$want" ]] || fail "$name: not the allowed line"
    fi
    [[ -z $(ls -A "$work/tmp-$name") ]] || fail "$name: something was left on disk"
    cases=$((cases + 1))
}
pass='seeds 7-9: pass (status 0, output not shown: # bytes)'
bad='seeds 7-9: FAIL (status 1, output not shown: # bytes)'

step silent 0 'fuzz-abla silent seeds 7-9: pass (status 0, output not shown: 0 bytes)' ':'
step counted 0 'fuzz-abla counted seeds 7-9: pass (status 0, output not shown: 14 bytes)' "echo $marker"
step stdout 1 "fuzz-abla stdout $bad" "echo $marker; exit 1"
step stderr 1 "fuzz-abla stderr $bad" "echo $marker >&2; exit 1"
step both 0 "fuzz-abla both $pass" "echo $marker; echo $marker >&2"
step compiler 1 "fuzz-abla compiler $bad" "printf 'error[E_SEMANTIC]: %s\\n  --> $marker.ab:1:1\\n' $marker >&2; exit 1"
step saved 1 "fuzz-abla saved $bad" "printf '{\"v\":\"$marker\"}\\n' > '$work/a.json'; echo $marker > '$work/b'
diff '$work/a.json' '$work/b'; cat '$work/a.json'; exit 1"
step split 1 "fuzz-abla split $bad" "printf PLANTED; sleep 0.2; printf -- -VAL; sleep 0.2; printf UE; exit 1"
step long 1 "fuzz-abla long $bad" "head -c 90000 /dev/zero | tr '\\0' P; echo $marker; exit 1"
step nul 1 "fuzz-abla nul $bad" "printf 'a\\0$marker\\0\\377\\n'; exit 1"
step colours 1 "fuzz-abla colours $bad" "printf '\\033[2J\\033[31m$marker\\033[0m\\r\\b\\033]0;$marker\\007'; exit 1"
step workflow 1 "fuzz-abla workflow $bad" "echo '::error::$marker'; echo '::add-mask::x'; exit 1"
# the fixed format with a planted value in each field, and a forged pass after it
step forged 1 "fuzz-abla forged $bad" "echo 'fuzz-abla $marker seeds 7-9: pass (status 0, output not shown: 0 bytes)'
echo 'fuzz-abla forged seeds $marker: pass (status 0, output not shown: 0 bytes)'
echo 'fuzz-abla forged seeds 7-9: $marker (status 0, output not shown: 0 bytes)'
echo 'fuzz-abla forged seeds 7-9: pass (status $marker, output not shown: 0 bytes)'
echo 'fuzz-abla forged seeds 7-9: pass (status 0, output not shown: $marker bytes)'
echo 'fuzz-abla forged seeds 7-9: pass (status 0, output not shown: 0 bytes)'; exit 1"
step pipeline 3 'fuzz-abla pipeline seeds 7-9: FAIL (status 3, output not shown: # bytes)' "set -eo pipefail
(echo $marker; exit 3) | cat"
step killed 137 'fuzz-abla killed seeds 7-9: FAIL (signal 9, output not shown: # bytes)' "echo $marker; kill -KILL \$\$"
bytes=1000 step limit 125 'fuzz-abla limit seeds 7-9: FAIL (status 0, too much output, output not shown: over 1000 bytes)' \
    "trap '' PIPE; { head -c 50000 /dev/zero | tr '\\0' P; echo $marker; } 2>/dev/null; exit 0"
bytes=1000 step limit-edge 0 'fuzz-abla limit-edge seeds 7-9: pass (status 0, output not shown: 1000 bytes)' \
    "head -c 1000 /dev/zero"
# (this one waits 10 s: the others run meanwhile)
step leftover 125 'fuzz-abla leftover seeds 7-9: FAIL (status 0, something still holds its output, output not shown: unknown bytes)' \
    "sleep 14 & echo $marker; exit 0" &
leftover=$!
cases=$((cases + 1))
if command -v timeout > /dev/null; then
    seconds=1 step timeout 124 'fuzz-abla timeout seeds 7-9: FAIL (status 124, output not shown: # bytes)' "echo $marker; sleep 30"
fi
# a count that fails, one that fails after a number, and one that is not a number: the step's 0 is not a pass
mkdir "$work/bin"
real=$PATH
for how in "echo $marker; exit 1" 'echo 0; exit 1' "echo $marker; exit 0"; do
    printf '#!/bin/sh\ncat > /dev/null\n%s\n' "$how" > "$work/bin/wc"
    chmod +x "$work/bin/wc"
    status=0
    PATH=$work/bin:$real "$shell" "$quiet" broken 7-9 true > "$work/out" 2> "$work/err" || status=$?
    [[ $status == 125 && ! -s $work/err && $(cat "$work/out") == \
        'fuzz-abla broken seeds 7-9: FAIL (status 0, its output was not counted, output not shown: unknown bytes)' ]] ||
        fail "a count that fails ($how) is not the allowed failure"
    cases=$((cases + 1))
done

# Stopped by a signal while a step that printed runs: its status is the signal's, and the step and what it started are gone.
printf 'echo %s\nsleep 31 &\necho "$! $$" > "%s/pids"\nwait\n' "$marker" "$work" > "$work/script"
"$shell" "$quiet" stopped 7-9 "$shell" "$work/script" > "$work/out" 2> "$work/err" &
started=$!
for ((tick = 0; tick < 100; tick++)); do [[ ! -s $work/pids ]] || break; sleep 0.1; done
[[ -s $work/pids ]] || fail 'stopped: the step did not start'
kill -TERM "$started"
status=0
wait "$started" || status=$?
started=''
[[ $status == 143 && ! -s $work/err ]] || fail "stopped: exit $status, not 143, or something in the errors"
[[ $(cat "$work/out") =~ ^'fuzz-abla stopped seeds 7-9: FAIL (signal 15, output not shown: '[0-9]+' bytes)'$ ]] ||
    fail 'stopped: not the allowed line'
read -r child parent < "$work/pids"
for ((tick = 0; tick < 50; tick++)); do kill -0 "$child" 2>/dev/null || kill -0 "$parent" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$child" 2>/dev/null && ! kill -0 "$parent" 2>/dev/null || fail 'stopped: the step is still running'
cases=$((cases + 1))

# Refused before anything runs: names, seeds and limits that are not the allowed form, and --show-output here.
refused() {
    local what=$1 status=0
    shift
    "$@" > "$work/out" 2> "$work/err" || status=$?
    [[ $status == 2 && ! -s $work/out && ! -e $work/ran ]] || fail "$what: exit $status, not 2, or the step ran"
    ! grep -q "$marker" "$work/err" || fail "$what: the refusal has the value"
    cases=$((cases + 1))
}
refused name "$shell" "$quiet" "$marker" 7 touch "$work/ran"
refused seeds "$shell" "$quiet" name "$marker" touch "$work/ran"
refused seeds-newline "$shell" "$quiet" name "7
$marker" touch "$work/ran"
refused limit env FUZZ_STEP_BYTES="$marker" "$shell" "$quiet" name 7 touch "$work/ran"
refused show "$shell" "$quiet" --show-output name 7 touch "$work/ran"
refused show-ci env CI=true "$shell" "$quiet" --show-output name 7 touch "$work/ran"
if [[ -e /proc/self/limits ]]; then
    # the limits first, in a step that only reports them; a hard limit of 0 cannot be raised, and the step does not start
    "$shell" "$quiet" limits 7 "$shell" -c "awk '/^Max core/ { print \$5, \$6 }' /proc/self/limits > '$work/limits'" > /dev/null
    [[ $(cat "$work/limits") == '1 1' ]] || fail 'limits: a step does not have one byte in both'
    refused zero "$shell" -c 'ulimit -c 0; exec "$@"' zero "$shell" "$quiet" name 7 touch "$work/ran"
else
    echo 'quiet step: the core limits are not checked here'
fi

# What run-tests.sh prints of a failed test (its last 5 lines) and keeps of it.
printf '#!/usr/bin/env bash\nfor n in 1 2 3 4 5 6 7 8; do echo %s; echo %s >&2; done\nexit 4\n' "$marker" "$marker" > "$work/noisy"
chmod +x "$work/noisy"
printf '%s %s noisy 7 %s\n' "$shell" "$quiet" "$work/noisy" > "$work/commands"
status=0
(cd "$root" && env -u RUN_TESTS_FILTER -u RUN_TESTS_SHARD -u RUN_TESTS_FULL -u RUN_TESTS_LIST RUN_TESTS_COMMANDS="$work/commands" \
    RUN_TESTS_OUTPUT="$work/results" JOBS=1 bash tools/run-tests.sh build/ablac) > "$work/printed" 2>&1 || status=$?
[[ $status != 0 ]] || fail 'run-tests: the failed step passed'
grep -F 'fuzz-abla noisy seeds 7: FAIL (status 4, output not shown: ' "$work/printed" > /dev/null ||
    fail 'run-tests: the failed step is not in what it prints'
if grep -r -q "$marker" "$work/printed" "$work/results"; then fail 'run-tests: a value is in what it prints or keeps'; fi
cases=$((cases + 1))

# The work folders (work-folders.sh), in a tree of their own: made 0700, refused when one is a link, kept outside CI, and
# gone in CI however the command ends, with its status, also when something it started is still writing in them.
new_tree() { # NAME: an empty tree in $tree, with its script in $folders
    tree=$work/tree-$1
    mkdir -p "$tree/tools/fuzz"
    cp "$root/tools/fuzz/work-folders.sh" "$tree/tools/fuzz/"
    folders=$tree/tools/fuzz/work-folders.sh
}
# a writer in a process group of its own, that makes its folder again whenever it is gone
cat > "$work/writer" <<'WRITER'
#!/usr/bin/env bash
echo $$ > "$1/writer"
while true; do mkdir -p "$1/build/fuzz-abla/a" "$1/build/fuzz-analysis-scalar"; echo x >> "$1/build/fuzz-abla/a/b"; done 2>/dev/null
WRITER
cat > "$work/command" <<'COMMAND'
#!/usr/bin/env bash
[[ $(ls -ld build/fuzz-abla | cut -c 1-10) == drwx------ && $(ls -ld build/fuzz-analysis-scalar | cut -c 1-10) == drwx------ ]] || exit 99
echo x > build/fuzz-abla/case
set -m
"$2" "$3" "$4" &
set +m
while [[ ! -s $4/writer ]]; do sleep 0.1; done
: > "$4/ready"
[[ $1 != wait ]] || { sleep 30; exit 98; }
exit "$1"
COMMAND
gone() {
    local pid try
    for try in 1 2 3 4 5; do
        [[ ! -e $tree/build/fuzz-abla && ! -e $tree/build/fuzz-analysis-scalar ]] || fail "folders $1: they are still there"
        sleep 0.1
    done
    pid=$(cat "$tree/writer")
    ! kill -0 "$pid" 2>/dev/null || fail "folders $1: the writer is still running"
}
folder_run() { # NAME EXPECTED-STATUS HOW [SIGNAL]
    local status=0 tree folders started=''
    trap '[[ -z $started ]] || kill -KILL "$started" 2>/dev/null' EXIT
    new_tree "$1"
    # (INT can be ignored here, as in a test that run-tests.sh starts, and a shell cannot undo that: perl does)
    set -m
    CI=true perl -e '$SIG{INT} = "DEFAULT"; exec { $ARGV[0] } @ARGV or exit 127' "$shell" "$folders" "$shell" "$work/command" "$3" "$shell" "$work/writer" "$tree" > "$tree/out" 2> "$tree/err" &
    started=$!
    set +m
    if [[ -n ${4:-} ]]; then
        for ((tick = 0; tick < 100; tick++)); do [[ ! -e $tree/ready ]] || break; sleep 0.1; done
        [[ -e $tree/ready ]] || fail "folders $1: the command did not start"
        kill "-$4" "$started"
    fi
    wait "$started" || status=$?
    started=''
    [[ $status == "$2" ]] || fail "folders $1: exit $status, not $2"
    gone "$1"
}
if [[ -d /proc/self ]]; then
    (folder_run pass 0 0) &
    pids=$!
    (folder_run failure 3 3) &
    pids="$pids $!"
    (folder_run term 143 wait TERM) &
    pids="$pids $!"
    (folder_run hup 129 wait HUP) &
    pids="$pids $!"
    (folder_run int 130 wait INT) &
    pids="$pids $!"
    for pid in $pids; do wait "$pid" || exit 1; done
    cases=$((cases + 5))
else
    echo 'quiet step: the folders with something still writing are not checked here (no /proc)'
fi
new_tree outside-ci
mkdir -p "$tree/build/fuzz-abla" "$tree/build/fuzz-analysis-scalar"
chmod 755 "$tree/build/fuzz-abla" "$tree/build/fuzz-analysis-scalar"
env -u CI -u GITHUB_ACTIONS "$shell" "$folders" "$shell" -c 'echo x > build/fuzz-abla/case' || fail 'folders: a run outside CI failed'
[[ -f $tree/build/fuzz-abla/case && $(ls -ld "$tree/build/fuzz-abla" | cut -c 1-10) == drwx------ ]] ||
    fail 'folders: a run outside CI does not keep them, or leaves their modes'
cases=$((cases + 1))
for link in build build/fuzz-abla build/fuzz-analysis-scalar; do
    tree=$work/linked-${link//\//-}
    mkdir -p "$tree/tools/fuzz" "$tree/elsewhere"
    cp "$root/tools/fuzz/work-folders.sh" "$tree/tools/fuzz/"
    [[ $link == build ]] || mkdir "$tree/build"
    ln -s "$tree/elsewhere" "$tree/$link"
    refused "folders-link-$link" "$shell" "$tree/tools/fuzz/work-folders.sh" touch "$work/ran"
done

# Upload paths: the workflows here, then each form in a .yml, a .yaml and a composite action.
check=$root/tools/fuzz/quiet-upload-check.sh
"$shell" "$check" > /dev/null || fail 'uploads: the workflows are refused'
: > "$work/none"
github() { # an empty .github in $g, with one workflow that has nothing wrong
    number=$((${number:-0} + 1))
    g=$work/repo$number/.github
    mkdir -p "$g/workflows" "$g/actions/a"
    printf 'jobs:\n  a:\n    steps:\n      - uses: actions/upload-artifact@x\n        with:\n          path: build/ci-logs/\n' > "$g/workflows/good.yml"
}
upload() { # EXPECTED-STATUS WHAT [REVIEWED], for the files in $g
    local status=0
    "$shell" "$check" "$g" "${3:-$work/none}" > "$work/out" 2> "$work/err" || status=$?
    [[ $status == "$1" ]] || fail "uploads: exit $status, not $1, for $2"
    cases=$((cases + 1))
}
# a step, as a workflow and as a composite action, in each file that can hold it
placed() { # EXPECTED-STATUS WHAT STEP
    local file
    for file in workflows/x.yml workflows/x.yaml actions/a/action.yml actions/a/action.yaml; do
        github
        printf 'jobs:\n  a:\n    steps:\n%s\n' "$3" > "$g/$file"
        upload "$1" "$2 in $file"
    done
    github
    printf 'runs:\n  steps:\n%s\n' "$3" > "$g/../action.yml"
    upload "$1" "$2 in action.yml"
}
placed 0 'a safe path' '      - uses: actions/upload-artifact@x
        with:
          path: build/test-results/'
placed 1 'a path' '      - uses: actions/upload-artifact@x
        with:
          path: build/fuzz-abl*'
placed 1 'a pages path' '      - uses: actions/upload-pages-artifact@x
        with:
          path: build'
placed 1 'a pages upload with no path' '      - uses: actions/upload-pages-artifact@x'
for cache in cache cache/save cache/restore; do
    placed 1 "a path of $cache" "      - uses: actions/$cache@x
        with:
          key: k
          path: |
            ~/x
            build"
done
placed 1 'an action that is not listed' '      - uses: someone/upload@x
        with:
          path: build/ci-logs/'
placed 1 'a local action outside its folder' '      - uses: ./.github/actions/../../x'
paths() { # EXPECTED-STATUS PATH, in a block and on one line
    github
    printf 'jobs:\n  a:\n    steps:\n      - uses: actions/upload-artifact@x\n        with:\n          name: n\n          path: |\n            build/ci-logs/\n            %s\n          retention-days: 3\n' "$2" > "$g/workflows/x.yml"
    upload "$1" "$2"
    github
    printf 'jobs:\n  a:\n    steps:\n      - name: up\n        if: always()\n        uses: actions/upload-artifact@x\n        with:\n          path: %s\n' "$2" > "$g/workflows/x.yml"
    upload "$1" "$2 on one line"
}
for path in build build/ . ./ './build/**' 'build//' 'build/./fuzz*' '**/*.log' 'build/f*/**' build/fuzz-abl? build/fuzz-analysis-scala* \
    '${{ inputs.logs }}' 'build/${{ matrix.x }}/*.out' build/ci-logs/../x ../x x/.. / /tmp/x '~/x' 'C:\x' \
    '${{ runner.temp }}/../x' '${{ runner.temp }}/a/..' '${{ github.workspace }}/build' '${{ github.workspace }}/../x' '"build/"' "'build'"; do
    paths 1 "$path"
done
for path in build/test-results/ 'build/ci-logs/*.log' '${{ runner.temp }}/x' build/fuzz-parsers/x.log "'build/ci-logs/'" \
    '${{ github.workspace }}/build/ci-logs/' build/ci-logs//x; do paths 0 "$path"; done
# what it cannot read
unread() { github; printf 'jobs:\n  a:\n    steps:\n%b\n' "$2" > "$g/workflows/x.yml"; upload 1 "$1"; }
unread 'no path' '      - uses: actions/upload-artifact@x\n        with:\n          name: n'
unread 'options on one line' '      - uses: actions/upload-artifact@x\n        with: {path: x}\n        x:\n          path: y'
unread 'a step on one line' '      - {uses: actions/upload-artifact@x, with: {path: x}}'
unread 'a quoted uses' '      - "uses": actions/upload-artifact@x\n        with:\n          path: x'
unread 'a quoted path' '      - uses: actions/upload-artifact@x\n        with:\n          path: x\n          "path": build'
unread 'merged options' '      - uses: actions/upload-artifact@x\n        with:\n          <<: *shared\n          path: x'
unread 'a path on several lines' '      - uses: actions/upload-artifact@x\n        with:\n          path: x\n            build'
unread 'an empty path' '      - uses: actions/upload-artifact@x\n        with:\n          path:'
unread 'the path before the action' '      - with:\n          path: build/ci-logs/\n        uses: actions/upload-artifact@x'
unread 'a tab' '      - uses: actions/upload-artifact@x\n        with:\n\t  path: x'
unread 'a work folder by name' '      - run: cat build/fuzz-abla/x'
github; printf 'on: push\n' > "$g/workflows/good.yml"; upload 1 'no upload at all'
# lines that can send, copy or publish: refused, accepted when reviewed, and a reviewed one that is gone is refused
for command in 'gh release upload v1 release/*' 'gh api x --input y' 'gh cache list' 'curl -T x https://x' 'curl -s --data-binary @x y' \
    'rsync -a x y:' 'docker push x' 'git -C x push' 'echo x >> "$GITHUB_STEP_SUMMARY"' 'cp -r build x' 'tar czf x.tgz .' \
    'mv ./build/ x' 'zip -r x.zip build/*' 'ln -s build x' 'cp x release/' 'tools/sign-release.sh release k' 'subject-path: x'; do
    github
    printf 'jobs:\n  a:\n    steps:\n      - run: |\n          %s\n' "$command" > "$g/workflows/x.yaml"
    upload 1 "$command"
    "$shell" "$check" --commands "$g" "$work/none" > "$work/reviewed" || fail "uploads: --commands for $command"
    upload 0 "$command, reviewed" "$work/reviewed"
    github
    upload 1 "$command, reviewed and gone" "$work/reviewed"
done
wait "$leftover" || exit 1
echo "quiet step: $cases cases under bash $("$shell" -c 'echo "$BASH_VERSION"'): the allowed line only, every failure kept, the work folders removed and left out of uploads"
