#!/usr/bin/env bash
# run-with-thread-state.sh SECONDS COMMAND [ARGUMENT ...]: runs the command with a time limit, as `timeout` does (status 124). When the limit
# is reached it first writes to standard error what each of the command's threads is doing: its state, processor time, and the
# system call or address it is in, twice a second apart, so that a wait for ever, a loop and a slow run look different. Stacks too where gdb is installed.
set -u
if [[ ${1:-} != --inside ]]; then
    [[ $# -ge 2 && $1 =~ ^[1-9][0-9]*$ ]] || { echo "usage: run-with-thread-state.sh SECONDS COMMAND [ARGUMENT ...]" >&2; exit 2; }
    seconds=$1; shift
    # (Only this script gets the signal: the command must still be there to look at.)
    exec timeout --foreground --signal=USR1 --kill-after=30 "$seconds" bash "${BASH_SOURCE[0]}" --inside "$seconds" "$@"
fi
seconds=$2; shift 2

look() {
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

late() {
    {
        echo "time limit of $seconds s reached by: $*"
        if [[ -d /proc/$command/task ]]; then
            look; sleep 1; echo "a second later:"; look
            if command -v gdb > /dev/null; then timeout 15 gdb -p "$command" -batch -ex 'thread apply all bt 16' 2>/dev/null; fi
        elif command -v sample > /dev/null; then sample "$command" 1 2>/dev/null
        fi
    } >&2
    kill -KILL "$command" 2>/dev/null
    exit 124
}

"$@" <&0 &
command=$!
trap 'late "$@"' USR1
trap 'kill -TERM "$command" 2>/dev/null' TERM INT HUP
status=0
wait "$command" || status=$?
exit "$status"
