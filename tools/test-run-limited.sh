#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
runner="$root/tools/run-limited.sh"

expected_virtual=65536
if [[ $(uname -s) == Darwin ]]; then
    # Darwin has no virtual-memory ulimit. The runner deliberately leaves the
    # caller's existing value unchanged there.
    expected_virtual=$(ulimit -S -v)
fi

limits=$(
    ABLA_MAX_MEMORY_MB=64 \
    ABLA_MAX_SECONDS=3 \
    ABLA_MAX_CPU_SECONDS=2 \
        "$runner" bash -c 'ulimit -v; ulimit -t; ulimit -c'
)
[[ $limits == "$expected_virtual"$'\n2\n0' ]] || exit 1

set +e
ABLA_MAX_MEMORY_MB=64 ABLA_MAX_SECONDS=3 \
    "$runner" bash -c 'exit 42'
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

# The command gets exactly its arguments (none, one, several, with spaces, empty ones and glob characters), with and
# without the foreground option. The runner is started by this test's own bash.
check_arguments() { # foreground [argument...]
    local foreground=$1 expected actual status=0
    shift
    expected=$(printf '%s:' "$#"; for argument in ${1+"$@"}; do printf '<%s>' "$argument"; done)
    actual=$(
        if [[ -n $foreground ]]; then export ABLA_RUN_LIMITED_FOREGROUND=1; else unset ABLA_RUN_LIMITED_FOREGROUND; fi
        ABLA_MAX_MEMORY_MB=64 ABLA_MAX_SECONDS=10 "$BASH" "$runner" \
            sh -c 'printf "%s:" "$#"; for argument do printf "<%s>" "$argument"; done; exit 7' sh ${1+"$@"} 2>&1
    ) || status=$?
    [[ $status -eq 7 && $actual == "$expected" ]] || {
        printf '[test-run-limited] foreground=%s: expected status 7 and %s, got status %s and %s\n' \
            "${foreground:-no}" "$expected" "$status" "$actual" >&2
        exit 1
    }
}
for foreground in '' 1; do
    check_arguments "$foreground"
    check_arguments "$foreground" one
    check_arguments "$foreground" 'two words' '' '*' '?[a-z]*' ' ' '' '--foreground' '$HOME'
    # A command with no arguments of its own, and no command at all.
    status=0
    ABLA_RUN_LIMITED_FOREGROUND=$foreground "$BASH" "$runner" false > /dev/null 2>&1 || status=$?
    [[ $status -eq 1 ]] || { printf '[test-run-limited] foreground=%s: false gave status %s\n' "${foreground:-no}" "$status" >&2; exit 1; }
    ABLA_RUN_LIMITED_FOREGROUND=$foreground "$BASH" "$runner" true ||
        { printf '[test-run-limited] foreground=%s: true failed\n' "${foreground:-no}" >&2; exit 1; }
    status=0
    usage_output=$(ABLA_RUN_LIMITED_FOREGROUND=$foreground "$BASH" "$runner" 2>&1) || status=$?
    [[ $status -eq 2 && $usage_output == usage:* ]] || { printf '[test-run-limited] no command: status %s, %s\n' "$status" "$usage_output" >&2; exit 1; }
done

nested_memory=$(
    unset ABLA_MAX_MEMORY_MB
    "$runner" bash -c '
        export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
        exec "$1" printenv ABLA_MAX_MEMORY_MB
    ' _ "$runner"
)
[[ $nested_memory == 2048 ]] || exit 1

marker="abla-limit-test-$$"
set +e
timeout_output=$(
    ABLA_MAX_MEMORY_MB=64 ABLA_MAX_SECONDS=1 \
        "$runner" \
        bash -c 'bash -c "sleep 30" "$1-child" & wait' _ "$marker" \
        2>&1
)
status=$?
set -e
[[ $status -eq 124 ]] || exit 1
[[ $timeout_output == *'time limit (1 s, ABLA_MAX_SECONDS) reached: killed after 1 wall-clock second(s)'* ]] || exit 1
if pgrep -f "$marker-child" >/dev/null; then
    printf '[test-run-limited] descendant process leaked after timeout\n' >&2
    pgrep -af "$marker-child" >&2
    exit 1
fi

# The CPU limit stops a busy command (SIGXCPU) and says which limit it was.
set +e
cpu_output=$(
    ABLA_MAX_MEMORY_MB=64 ABLA_MAX_SECONDS=60 ABLA_MAX_CPU_SECONDS=1 \
        "$runner" bash -c 'while :; do :; done' 2>&1
)
status=$?
set -e
[[ $status -eq 152 ]] || exit 1
[[ $cpu_output == *'CPU time limit (1 s, ABLA_MAX_CPU_SECONDS) reached'* ]] || exit 1

set +e
invalid_output=$(ABLA_MAX_MEMORY_MB=unlimited "$runner" true 2>&1)
status=$?
set -e
[[ $status -eq 2 ]] || exit 1
[[ $invalid_output == *'must be a positive integer'* ]] || exit 1

if [[ $(uname -s) == Linux ]]; then
    bash "$root/tests/cases/run-limited/parent-death.sh" "$runner"
fi
# The macOS supervisor (a shell script) runs on every host, so Linux exercises it too: its
# process-group, signal, deadline and start-up-race cases, and every exit code.
bash "$root/tests/cases/run-limited/darwin-parent-death.sh" "$runner"

printf '%s\n' 'limited runner tests passed'
