#!/usr/bin/env bash
# Runs one step and prints only its name, seeds, status and byte count.
#   tools/fuzz/quiet-step.sh NAME SEEDS COMMAND...
# The step's output and errors go through one pipe to a program that counts bytes. NAME is lowercase letters, digits, +
# and -; SEEDS is N, A-B or -. It exits with the step's status. A step that exits 0 still fails (125) when its output
# passes the limit (FUZZ_STEP_BYTES, 16 MiB by default), when something it started still holds the pipe 10 s after it
# ended, or when the count fails. A step that reaches its time limit (FUZZ_STEP_SECONDS, 1800 by default, where there is a
# timeout command) exits 124. A signal to this script stops the step, and is its status. On Linux both core limits are
# one byte before the step starts, or it does not start; elsewhere this sets none.
# --show-output first shows the step's output instead, on a terminal only, outside CI and the suite.
# Runs under bash 3.2.
set -uo pipefail
LC_ALL=C
export LC_ALL
refuse() { printf 'quiet-step: %s\n' "$1" >&2; exit 2; }
show=0
if [[ ${1:-} == --show-output ]]; then
    if [[ -n ${CI:-} || -n ${GITHUB_ACTIONS:-} || -n ${RUN_TESTS_OUTPUT:-} || -n ${ABLA_SUITE_JOBS:-} || ! -t 1 || ! -t 2 ]]; then
        refuse '--show-output is only for a terminal, outside CI and the suite'
    fi
    show=1
    shift
fi
(($# >= 3)) || refuse 'usage: quiet-step.sh NAME SEEDS COMMAND...'
name=$1 seeds=$2
shift 2
[[ $name =~ ^[a-z][a-z0-9+-]{0,39}$ ]] || refuse 'a step name is up to 40 lowercase letters, digits, + and -'
[[ $seeds =~ ^(-|[0-9]{1,9}(-[0-9]{1,9})?)$ ]] || refuse 'the seeds are N, A-B or -'
limit=${FUZZ_STEP_BYTES:-16777216} seconds=${FUZZ_STEP_SECONDS:-1800}
[[ $limit =~ ^[1-9][0-9]{0,9}$ && $seconds =~ ^[1-9][0-9]{0,5}$ ]] || refuse 'the limits are whole numbers'
umask 077
if [[ $(uname -s) == Linux ]]; then
    prlimit --pid $$ --core=1:1 >/dev/null 2>&1 || refuse 'cannot set the core limits to one byte: nothing was run'
    [[ $(awk '/^Max core file size/ { print $5 ":" $6 }' /proc/self/limits) == 1:1 ]] ||
        refuse 'the core limits are not one byte: nothing was run'
fi
if ((show)); then
    "$@"
    exit $?
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/quiet-step.XXXXXXXX" 2>/dev/null) || refuse 'cannot make a directory for the pipe: nothing was run'
step='' counter='' signal=0
# (the directory has the pipe and the count)
finish() {
    [[ -z $counter ]] || kill -KILL "$counter" 2>/dev/null
    rm -rf -- "${work:?}"
}
trap finish EXIT
stop() {
    signal=$1
    [[ -z $step ]] || kill -TERM -- "-$step" 2>/dev/null || kill -TERM "$step" 2>/dev/null
}
trap 'stop 1' HUP
trap 'stop 2' INT
trap 'stop 15' TERM
mkfifo "$work/pipe" 2>/dev/null || refuse 'cannot make the pipe: nothing was run'
# (from here bash's own messages, such as of a process that was stopped, are not shown)
exec 2>/dev/null
(
    trap '' HUP INT TERM
    head -c "$((limit + 1))" | wc -c | tr -d ' ' > "$work/count"
    exit "$((PIPESTATUS[0] | PIPESTATUS[1] | PIPESTATUS[2]))"
) < "$work/pipe" 2>/dev/null &
counter=$!
# The step is a process group of its own (set -m), so a signal reaches what it started.
set -m
if command -v timeout >/dev/null 2>&1; then
    timeout -k 10 "$seconds" "$@" > "$work/pipe" 2>&1 < /dev/null &
else
    "$@" > "$work/pipe" 2>&1 < /dev/null &
fi
step=$!
set +m
[[ $signal == 0 ]] || stop "$signal"
while true; do
    seen=$signal
    wait "$step" 2>/dev/null
    status=$?
    [[ $signal != "$seen" ]] || break
done
waited=0
while kill -0 "$counter" 2>/dev/null && ((waited < 100)); do
    sleep 0.1
    waited=$((waited + 1))
done
problem=''
if kill -0 "$counter" 2>/dev/null; then
    problem='something still holds its output'
    kill -KILL -- "-$step" 2>/dev/null
    kill -KILL "$counter" 2>/dev/null
    wait "$counter" 2>/dev/null
else
    wait "$counter" 2>/dev/null || problem='its output was not counted'
fi
counter=''
count=$(head -c 20 "$work/count" 2>/dev/null | tr -d '\n')
# (a count that comes after its program was stopped is no count)
if [[ -n $problem || ! $count =~ ^[0-9]{1,10}$ ]]; then
    count=unknown
    [[ -n $problem ]] || problem='its output was not counted'
elif ((count > limit)); then
    count="over $limit"
    problem='too much output'
fi
((signal == 0)) || status=$((128 + signal))
if ((status > 128)); then ended="signal $((status - 128))"; else ended="status $status"; fi
if ((status == 0)) && [[ -z $problem ]]; then
    printf 'fuzz-abla %s seeds %s: pass (%s, output not shown: %s bytes)\n' "$name" "$seeds" "$ended" "$count" || exit 125
    exit 0
fi
printf 'fuzz-abla %s seeds %s: FAIL (%s%s, output not shown: %s bytes)\n' "$name" "$seeds" "$ended" "${problem:+, $problem}" "$count"
((status != 0)) || status=125
exit "$status"
