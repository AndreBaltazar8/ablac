#!/usr/bin/env bash
# Runs a command with the fuzz work folders ready: build/fuzz-abla and build/fuzz-analysis-scalar, 0700, under umask 077.
#   tools/fuzz/work-folders.sh COMMAND...
# Nothing runs when build or a work folder is a link. In CI the folders are removed when the command ends, or when HUP, INT
# or TERM stops it: what it started and left running is stopped first (found by a variable only this run has), and the
# folders must stay gone. It exits with the command's status, 128 and the signal's number when a signal stopped it, and
# 125 when that status is 0 but a folder could not be removed. Runs under bash 3.2 (where there is no /proc, as on macOS,
# only the command and its process group are stopped).
set -uo pipefail
LC_ALL=C
export LC_ALL
(($# > 0)) || { echo 'usage: work-folders.sh COMMAND...' >&2; exit 2; }
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd) || exit 2
cd -- "${root:?}" || exit 2
umask 077
for folder in build build/fuzz-abla build/fuzz-analysis-scalar; do
    if [[ -L $folder ]]; then echo "fuzz-abla: $folder is a link: nothing was run" >&2; exit 2; fi
done
mkdir -p build/fuzz-abla build/fuzz-analysis-scalar && chmod 700 build/fuzz-abla build/fuzz-analysis-scalar ||
    { echo 'fuzz-abla: cannot make the work folders: nothing was run' >&2; exit 2; }
if [[ -z ${CI:-}${GITHUB_ACTIONS:-} ]]; then exec "$@"; fi

id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
[[ $id =~ ^[0-9a-f]{32}$ ]] || { echo 'fuzz-abla: no random number: nothing was run' >&2; exit 2; }
child='' signal=0
stop() {
    signal=$1
    [[ -z $child ]] || kill -TERM -- "-$child" 2>/dev/null
}
trap 'stop 1' HUP
trap 'stop 2' INT
trap 'stop 15' TERM
# Stops each process that has this run's variable: 0 when there was none. This script does not have it itself.
stop_started() {
    local environ pid found=1
    for environ in /proc/[0-9]*/environ; do
        pid=${environ#/proc/}
        pid=${pid%/environ}
        if { tr '\0' '\n' < "$environ" | grep -x "FUZZ_WORK_RUN=$id" > /dev/null; } 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null
            found=0
        fi
    done
    return $((1 - found))
}
set -m
FUZZ_WORK_RUN=$id "$@" < /dev/null &
child=$!
set +m
[[ $signal == 0 ]] || stop "$signal"
while true; do
    seen=$signal
    wait "$child" 2>/dev/null
    status=$?
    [[ $signal != "$seen" ]] || break
done
((signal == 0)) || status=$((128 + signal))
# From here a signal changes nothing: the folders go first.
trap '' HUP INT TERM
kill -KILL -- "-$child" 2>/dev/null
removed=0
for ((try = 0; try < 50; try++)); do
    stop_started
    quiet=$?
    rm -rf -- "${root:?}/build/fuzz-abla" "${root:?}/build/fuzz-analysis-scalar" 2>/dev/null
    if ((quiet == 0)) && [[ ! -e build/fuzz-abla && ! -e build/fuzz-analysis-scalar ]]; then
        removed=1
        break
    fi
    sleep 0.1
done
if ((removed == 0)); then
    echo 'fuzz-abla: the work folders could not be removed' >&2
    ((status != 0)) || status=125
fi
exit "$status"
