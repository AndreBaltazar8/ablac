#!/usr/bin/env bash
# run-with-thread-state.sh SECONDS[,SECONDS...] COMMAND [ARGUMENT ...]: runs the command with a time limit, the last number, as `timeout` does
# (status 124). When the limit is reached it first writes to standard error what each of the command's threads is doing: its state,
# processor time, and the system call or address it is in, twice a second apart, so that a wait for ever, a loop and a slow run look
# different. Stacks too where gdb is installed. At each earlier number it writes the same and lets the command go on.
set -u
if [[ ${1:-} != --inside ]]; then
    [[ $# -ge 2 && $1 =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || { echo "usage: run-with-thread-state.sh SECONDS[,SECONDS...] COMMAND [ARGUMENT ...]" >&2; exit 2; }
    times=$1; shift
    # (Only this script gets the signal: the command must still be there to look at.)
    exec timeout --foreground --signal=USR1 --kill-after=30 "${times##*,}" bash "${BASH_SOURCE[0]}" --inside "$times" "$@"
fi
times=$2; shift 2

threads() {
    local task call
    for task in /proc/"$command"/task/*; do
        # (Read here, not by another program: the system lets only a parent see it.)
        call=; read -r call 2>/dev/null < "$task/syscall" || :
        # Without the name, which may hold spaces: state, and processor time of the program and the system in ticks.
        printf 'thread %s: %s, waits in %s, call %s\n' "${task##*/}" \
            "$(sed 's/^.*) //' "$task/stat" 2>/dev/null | awk '{print "state " $1 ", ticks " $12 "+" $13}')" \
            "$(cat "$task/wchan" 2>/dev/null)" "$call"
    done
}

look() {
    echo "after $SECONDS s, limit ${times##*,} s: $*"
    if [[ -d /proc/$command/task ]]; then
        threads; sleep 1; echo "a second later:"; threads
        if command -v gdb > /dev/null; then timeout 15 gdb -p "$command" -batch -ex 'thread apply all bt 16' 2>/dev/null; fi
    elif command -v sample > /dev/null; then sample "$command" 1 2>/dev/null
    fi
} >&2

"$@" <&0 &
command=$!
# Sends this script USR2 at each of the earlier times.
(
    trap 'kill "$pause" 2>/dev/null; exit' TERM
    before=0; rest=$times
    while [[ $rest == *,* ]]; do
        sleep $((${rest%%,*} - before)) & pause=$!
        wait "$pause"
        kill -USR2 $$ 2>/dev/null || exit
        before=${rest%%,*}; rest=${rest#*,}
    done
) < /dev/null > /dev/null 2>&1 &
clock=$!
trap 'looked=1; look "$@"' USR2
trap 'look "$@"; kill -KILL "$command" 2>/dev/null; kill "$clock" 2>/dev/null; exit 124' USR1
trap 'kill -TERM "$command" 2>/dev/null' TERM INT HUP
# A signal that is handled ends the wait with the signal's status, also when the command ends during the look: the next wait has the command's own.
looked=1
while [[ $looked == 1 ]]; do
    looked=0; status=0
    wait "$command" || status=$?
    if ((status > 128)) && kill -0 "$command" 2>/dev/null; then looked=1; fi
done
kill "$clock" 2>/dev/null
exit "$status"
