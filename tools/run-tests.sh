#!/usr/bin/env bash
# Runs the test suite's commands (the recipe of `make test-serial`) several at a
# time: `make test`, or
#
#   tools/run-tests.sh [compiler]
#
# Each command runs in the repository root, with its output in a log of its
# own. The commands that can't run beside test-self-hosted.sh (listed in
# serial_reason below) start once it has ended. Except for test-self-hosted.sh
# and the commands that wait for it, the commands with the longest known times
# in the history that is used start first.
#
# Scripts in tools/test-fast-builds.txt build at --fast; RUN_TESTS_FULL=1
# (`make test-full`) builds them for release.
#
# The suite's builds carry no DWARF line tables (ABLA_DEBUG=0, unless the caller sets
# ABLA_DEBUG): a --fast build's debug information is 7% to 9% of its compile time and
# no test but a few reads it. The scripts that read it (test-ct.sh,
# test-programmable-build.sh, test-wasm-debug-reproducible.sh) set ABLA_DEBUG=1 for
# themselves, and others build with an explicit -g. RUN_TESTS_DEBUG=default leaves
# ABLA_DEBUG unset (--fast builds carry debug information, release builds do not), the
# way the suite ran before; RUN_TESTS_DEBUG=1 sets ABLA_DEBUG=1 for every build. To triage
# a failing command, re-run it with RUN_TESTS_DEBUG=1: a crash then prints a stack with
# source locations, which a build without debug information cannot.
#
# Environment:
#   JOBS                 concurrent command slots (default: the number of CPUs)
#   RUN_TESTS_MIN_FREE   no command starts while the system's free memory is
#                        under this percentage, unless none is running
#                        (default 25; 0 turns the check off)
#   RUN_TESTS_OUTPUT     the results directory (default build/test-results/suite;
#                        emptied first, so do not use a directory that has
#                        anything to keep, such as the saved history)
#   RUN_TESTS_COMMANDS   a file of commands, one per line, to run instead of the
#                        recipe (with $(COMPILER) already substituted)
#   RUN_TESTS_FILTER     an extended regex: run only the commands it matches
#   RUN_TESTS_EXCLUDE    an extended regex: leave out the commands it matches
#                        (a step a caller already runs on its own)
#   RUN_TESTS_HISTORY    the results of an earlier run (a results.tsv) whose
#                        times order this one (default:
#                        build/test-results/suite-history.tsv, which a run can
#                        update at its end). If the file to use, also one given
#                        here, is missing or empty, tools/test-times.tsv is used
#                        instead. It is always used when RUN_TESTS_SHARD is not
#                        empty. (The split into shards can use a second table:
#                        see RUN_TESTS_SHARD below.)
#
# Results: <output>/results.tsv (n, exit status, seconds, command, CPU seconds
# of the command and what it ran; n is the command's line in the recipe or in RUN_TESTS_COMMANDS), <output>/<n>.log, and
# <output>/failures.txt (in a complete run, one line per failed command). A CPU value of 0 can also mean that it could not be
# measured, read or saved. The value never decides whether a command passes, but a record whose CPU field is not valid is
# refused. If these results are later used as a table for the split into shards, a CPU value can become its command's cost. So
# it can change which shard runs a command. (shard_filter has the rule.)
#
# Exits 0 after a complete run with no failure, and in list mode (RUN_TESTS_LIST=1, which may list nothing). Exits 1 after a
# complete run with a failed command. It also exits 1, in list mode too, when its cd to the project fails: that cd is checked,
# and it is an exception to the 2 for errors before commands start. In a complete run, the ends of the failed logs come after
# the total.
# They are extra detail, and errors in printing them are not checked. Exits 2 when JOBS or RUN_TESTS_SHARD is not valid, when
# an error is found in the command list or its selection, when a run that is not list mode selects no command, and when a
# required file, record, result or print (a PASS line too) is found to fail. It also exits 2 when cmp or ls is not on PATH, when
# the results directory cannot be removed, made or listed or is not empty, when a required time cannot be read or worked out,
# and when wait gives another status than 0, if these errors are found. A command's log and input are required: when bash
# cannot set them up, the command is not started, and it gets no status and no result. It says why, if that can be printed. INT
# and TERM end it with 130 once their trap is set, if the signal was not ignored when bash started (general knowledge). Bash can
# wait for a foreground command first (general knowledge).
# That is for a shell without errexit. If a normal run (one that is not list mode) inherits errexit, through SHELLOPTS for
# example, it can still stop early, before or after commands start and even before its first or last lines, with another status
# than 0, such as 1. If the process of a command ends without its record, it can also wait forever. It cannot end with 0 that
# way, but it need not end with 2 after an error that it counts (one when it reads its start time is such an error too), and the
# final checks, the last lines and the INCOMPLETE marks can be missing. List mode also works with errexit. There, and before a
# normal run goes on to run commands, each error that stops the runner with 2 (see above) still does, also when its message
# cannot be printed. (A signal such as SIGPIPE can still end the runner.)
# As before, some of the runner's own steps before the first command are not checked. (The process of each command has others,
# such as splitting PATH.) In both modes, the runner's include finding the project, finding the number of CPUs when JOBS is not
# set, reading the compiler's checksum and the stamp, removing the compiler cache and writing the stamp. In a normal run, they
# also include sourcing suite-wall-limit.sh, setting up the CPUs and slots, and printing the "suite:" and "running" lines. With
# errexit, a failure in one of these named steps can end the runner with another status than 0, which need not be 2. But a
# failure to read the checksum or the
# stamp does not end the runner through errexit. For the number of CPUs, getconf and then echo
# must both fail. That is before the check of JOBS. Without errexit, that check refuses text that is not valid, with 2, but a
# number that is valid and wrong is used. Without errexit, the runner can go on after a failure in one of the other named
# steps, and
# it can still end with 0 when everything else passes. But when suite-wall-limit.sh is missing, a shell in POSIX mode can end
# there with another status than 0. A failure in one of these named steps cannot turn a failed or incomplete run into 0. (An
# export of
# a name that is read-only and a trap that fails are also not checked. That is known only from reading this file, and nothing is
# claimed about them for every caller.)
# When a command's log or input cannot be set up with errexit on, its process may end there without its record, so the run can
# wait forever, or it may leave a record that is refused. Which one depends on bash. The runner itself still cannot end with 0.
# While a command's log is open for it and for the shell of its process, any message that this shell prints on stderr can go to
# that log: that a shell was killed, an error in a fork, or the lines of bash -x, for example. So a line in <n>.log need not be
# from the command, and the ends of the failed logs can show such lines. They change no result and no exit status. If
# BASH_XTRACEFD names a separate trace file, the trace lines can go there, and not to <n>.log or stderr. To set up the log and
# input, that shell also saves its own files under free numbers. If too few are free, the command is not started, so a run that
# could work before can end with 2.
# records_ran shows only that bash set up the two and entered the group that calls the timing shell. If no report says that a
# command was not started, that does not show even that. Neither shows that the timing shell or the command started.
# A missing or unstartable shell or command can look like a status such as 126 or 127.
# Once it goes on to run its selected commands, a run that ends with 2 is INCOMPLETE, and none of its PASS lines is a test
# result, even those before its first error. If they can be printed, these say INCOMPLETE: the PASS and FAIL result lines after
# the runner itself counts an error (the process of a command can report one earlier), the line before the failed logs, and
# the last line. So do results.tsv and failures.txt, if each is there and can be marked.
# It prints no total, but one whose own print failed may be visible, in part or in full.
# A process that ends without leaving its record can make the run wait forever instead. Some errors cannot be found, such as
# an output error that bash does not report. The runner needs cmp and ls as well as the tools it always did.
# What these comments say that bash or other tools do is general knowledge where the code of this file does not show it.
set -uo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
case ${RUN_TESTS_DEBUG:-} in
    default) ;;
    1) export ABLA_DEBUG=1 ;;
    *) export ABLA_DEBUG=${ABLA_DEBUG:-0} ;;
esac
compiler=${1:-build/ablac}
jobs=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}
# A test that runs commands of its own at once (test-self-hosted, the compile-time parity harness) takes 2 workers
# under the suite, not one per CPU on top of these jobs: ABLA_SUITE_JOBS says it is running here.
export ABLA_SUITE_JOBS=$jobs
min_free=${RUN_TESTS_MIN_FREE:-25}
output=${RUN_TESTS_OUTPUT:-$project_root/build/test-results/suite}
filter=${RUN_TESTS_FILTER:-}
exclude=${RUN_TESTS_EXCLUDE:-}
history_file=$project_root/build/test-results/suite-history.tsv
history=${RUN_TESTS_HISTORY:-$history_file}
# A tree that has not run the suite yet has no history: tools/test-times.tsv (a results.tsv of a whole run, refreshed
# now and then) orders the longest commands first there too.
[[ -s $history ]] || history=$project_root/tools/test-times.tsv
[[ $jobs =~ ^[1-9][0-9]*$ ]] || { echo "JOBS must be a positive integer, got $jobs" >&2 || :; exit 2; }
[[ $output == /* ]] || output=$PWD/$output

# Stops with 2, before any command starts or at the end of an incomplete run. records_list_error reports one error in the
# command list or its selection, so that several can be shown before the run stops. A message that cannot be printed changes
# neither the 2 nor the count, with errexit too. (Only the status of the print is ignored.)
records_stop() { printf 'run-tests: %s\n' "$1" >&2 || :; exit 2; }
records_list_errors=0
records_list_error() { printf 'run-tests: %s\n' "$1" >&2 || :; records_list_errors=$((records_list_errors + 1)); }
# An error that the runner counts once it goes on to run the commands. It does not stop the other commands, and the run ends
# with 2, if it ends by itself. (A normal run with errexit can end in other ways, for example when a message cannot be printed:
# see above.)
records_bad_count=0
records_error() { printf 'run-tests: INCOMPLETE: %s\n' "$1" >&2; records_bad_count=$((records_bad_count + 1)); }
# Compares its lines, each with a newline, with a file. The status is cmp's when that is not 0.
records_same() { printf '%s\n' "${@:2}" | cmp -s - "$1"; } # file line...
# Runs a comparison that ends with cmp. Reports a difference or an error with the given function. (errexit cannot end the shell
# at the comparison, or in records_list_error. It can in records_error.)
records_compare() { # function text comparison...
    local how=0
    "${@:3}" || how=$?
    case $how in
        0) ;;
        1) "$1" "$2" ;;
        *) "$1" "cmp could not compare (status $how), so this could not be ruled out: $2" ;;
    esac
}

cd "$project_root" || exit 1
type -P cmp >/dev/null || records_stop "cmp is needed, and it is not on PATH"
type -P ls >/dev/null || records_stop "ls is needed, and it is not on PATH"
rm -rf "${output:?}" || records_stop "cannot remove the old results in $output"
mkdir -p "$output" || records_stop "cannot make the results directory $output"
# (Only whether ls printed anything at all is used. The "." comes only after ls ended with 0.)
records_folder=$(ls -A "$output" && echo .) || records_stop "ls cannot list the results directory $output"
[[ $records_folder == . ]] || records_stop "the results directory $output is not empty after it was made"

# The suite's builds share the default cache, so a rerun reuses what the same
# compiler built. Its entries key on the compiler: another one's are only garbage.
# A caller may pass the payload itself. readlink -f also accepts a missing
# final component, so only select a companion that actually exists.
compiler_payload=$compiler
[[ ! -f $compiler.bin ]] || compiler_payload=$compiler.bin
compiler_stamp=$(cksum <"$compiler_payload" 2>/dev/null || true)
stamp_file=$project_root/build/.abla-cache.compiler
if [[ -z $compiler_stamp || ! -f $stamp_file || $(<"$stamp_file") != "$compiler_stamp" ]]; then
    rm -rf "$project_root/build/.abla-cache"
    printf '%s\n' "$compiler_stamp" >"$stamp_file"
fi

# Why a command waits for test-self-hosted.sh (empty: it needn't), whose driver
# reruns these suite scripts in the same build directories.
serial_reason() { # command
    case $1 in
        *tools/test-unsafe-stack-memory.sh* | *tools/test-borrow-duplicates.sh*)
            echo "test-self-hosted.sh reruns it in the same build directory" ;;
    esac
}

# The system's free memory, in percent (100 where it can't be read).
free_percent() {
    if command -v memory_pressure >/dev/null 2>&1; then
        memory_pressure 2>/dev/null |
            awk -F': ' '/free percentage/ { gsub("%", "", $2); print $2 + 0; found = 1 }
                END { if (!found) print 100 }'
    elif [[ -r /proc/meminfo ]]; then
        awk '/^MemTotal:/ { total = $2 } /^MemAvailable:/ { available = $2 }
            END { print (total > 0 ? int(available * 100 / total) : 100) }' /proc/meminfo
    else
        echo 100
    fi
}

seconds_now() { node -p '(Date.now() / 1000).toFixed(1)'; }

# The commands, one per line.
if [[ -n ${RUN_TESTS_COMMANDS:-} ]]; then
    cp "$RUN_TESTS_COMMANDS" "$output/commands.txt" || records_stop "cannot copy the command list $RUN_TESTS_COMMANDS"
else
    MAKEFLAGS= MFLAGS= make -s -n -o ablac -o "$compiler" test-serial \
        COMPILER="$compiler" >"$output/commands.txt" || records_stop "make cannot list the suite's commands"
fi

# Cache command text and self-hosted membership once, including blank recipe lines.
# Indexed arrays keep this compatible with the macOS system Bash (3.2).
# This array is the one list of the run: command n is commands[n-1], for its selection, its start and its result.
commands=()
self_hosted_commands=()
command=
while IFS= read -r command; do
    commands+=("$command")
    # (A correct read never gives one. With one, two commands could look like one, and printing them would give the same bytes.)
    [[ $command != *$'\n'* ]] || records_list_error "command ${#commands[@]} was read with a newline in it, so the commands are not known: $command"
    if [[ $command == *tools/test-self-hosted.sh* ]]; then
        self_hosted_commands[${#commands[@]}]=1
    fi
done <"$output/commands.txt" || records_stop "cannot read the command list $output/commands.txt"
# Compares commands.txt with the commands in the array and then the given text (what follows the last newline), as cmp does.
records_list_matches() { # text
    {
        if ((${#commands[@]} > 0)); then printf '%s\n' "${commands[@]}"; fi
        printf '%s' "$1"
    } | cmp -s - "$output/commands.txt"
}
# (After its last line, read leaves what follows the last newline in `command`.)
[[ -z $command ]] || records_list_error "the command list does not end with a newline, so its last command would be lost: $command"
records_compare records_list_error "the command list could not be read exactly: $output/commands.txt" records_list_matches "$command"

# RUN_TESTS_SHARD=i/n runs shard i of n (1-based). The largest wall-time commands start on separate shards. The remaining units
# are dealt out by CPU seconds, else wall seconds, else 20, largest first to the cheapest shard so far. test-self-hosted.sh and
# the commands that wait for it are one unit (they share its build directories).
# The split must not depend on a run's own history, so that each machine of a CI matrix can make the same one. So a sharded run
# does not read that history. It uses tools/test-times.tsv. A split into more than one shard can also use
# tools/test-times-release.tsv (see shard_release_times and shard_filter). tools/test-shards.sh checks the split.
shard_index=1
shard_count=1
if [[ -n ${RUN_TESTS_SHARD:-} ]]; then
    [[ $RUN_TESTS_SHARD =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] || { echo "RUN_TESTS_SHARD must look like 1/2, got $RUN_TESTS_SHARD" >&2 || :; exit 2; }
    shard_index=${BASH_REMATCH[1]}
    shard_count=${BASH_REMATCH[2]}
    ((shard_index <= shard_count)) || { echo "RUN_TESTS_SHARD: shard $shard_index of $shard_count" >&2 || :; exit 2; }
    history=$project_root/tools/test-times.tsv
fi
# A release-mode run (RUN_TESTS_FULL=1: the release's static suite, gate-release) splits by tools/test-times-release.tsv where it
# knows a command: release-mode builds cost differently, and a test such as test-image-identity.sh is long only there (1,420 s
# in release run 45983722873, where the fast-mode table's split put it on test-self-hosted.sh's shard).
shard_release_times=
if [[ -n ${RUN_TESTS_FULL:-} && -s $project_root/tools/test-times-release.tsv ]]; then shard_release_times=$project_root/tools/test-times-release.tsv; fi
# With shards, the last line out is "end<TAB><number of lines>", so that lost lines, or all of them, do not look like a small shard.
shard_filter() { # <number of lines>; "n<TAB>command<TAB>group" lines in, the lines of this shard out
    if ((shard_count == 1)); then cat; return; fi
    awk -F'\t' -v expected="$1" -v history="$project_root/tools/test-times.tsv" -v release="$shard_release_times" -v idx="$shard_index" -v count="$shard_count" '
        function key(command) { gsub(/[^ ;]*ablac[^ ;]*/, "COMPILER", command); return command }
        function read_times(file,    line, field, k) {
            while ((getline line < file) > 0) {
                split(line, field, "\t")
                if (field[3] ~ /^[0-9.]+$/) {
                    k = key(field[4]); wall[k] = field[3] + 0
                    cost[k] = (field[5] + 0 > 0 ? field[5] + 0 : wall[k])
                }
            }
            close(file)
        }
        BEGIN {
            read_times(history)
            if (release != "") read_times(release)
        }
        {
            lines++; number[lines] = $1; text[lines] = $0
            k = key($2); u = ($3 == 1 ? 0 : lines)
            unit[lines] = u; unitcost[u] += (k in cost ? cost[k] : 20)
            w = (k in wall ? wall[k] : 20)
            if (w > unitwall[u]) unitwall[u] = w
            if (!(u in first)) first[u] = lines
        }
        END {
            if (lines + 0 != expected + 0) exit 1   # (not every line arrived)
            # The units by cost, longest first (ties: the earlier command).
            for (u in unitcost) order[++units] = u + 0
            for (i = 1; i <= units; i++) for (j = i + 1; j <= units; j++) {
                a = order[i]; b = order[j]
                if (unitcost[b] > unitcost[a] || (unitcost[b] == unitcost[a] && first[b] < first[a])) { order[i] = b; order[j] = a }
            }
            for (s = 1; s <= count; s++) load[s] = 0
            # Keep the longest indivisible commands apart before balancing CPU work.
            for (s = 1; s <= count && s <= units; s++) {
                leader = -1
                for (i = 1; i <= units; i++) {
                    u = order[i]
                    if (u in shard) continue
                    if (leader < 0 || unitwall[u] > unitwall[leader] ||
                        (unitwall[u] == unitwall[leader] && first[u] < first[leader])) leader = u
                }
                shard[leader] = s; load[s] = unitcost[leader]
            }
            for (i = 1; i <= units; i++) {
                if (order[i] in shard) continue
                best = 1
                for (s = 2; s <= count; s++) if (load[s] < load[best]) best = s
                shard[order[i]] = best; load[best] += unitcost[order[i]]
            }
            for (l = 1; l <= lines; l++) {
                if (!(unit[l] in shard)) exit 1   # (a command in no shard)
                if (shard[unit[l]] == idx) { print text[l]; printed++ }
            }
            print "end\t" (printed + 0)
        }' | cut -f1,2
}

# The numbers of the selected commands ("n<TAB>command<TAB>group" lines in): test-self-hosted.sh first, then the longest known
# time in the history that is used (the others keep the recipe's order, after the known ones).
order() {
        awk -F'\t' -v history="$history" -v compiler="$compiler" '
            function key(command) {
                # The compiler differs between runs; the command does not.
                gsub(/[^ ;]*ablac[^ ;]*/, "COMPILER", command)
                return command
            }
            BEGIN {
                while ((getline line < history) > 0) {
                    split(line, field, "\t")
                    if (field[3] ~ /^[0-9.]+$/) known[key(field[4])] = field[3]
                }
            }
            # test-self-hosted.sh goes first of all: the commands in serial_reason wait for it, so a late start
            # of it leaves them (and the run) waiting at the end.
            { k = key($2); rank = (k in known ? known[k] : -1); if ($2 ~ /tools\/test-self-hosted\.sh/) rank = 1000000
              print rank "\t" $1 }' |
        sort -t $'\t' -k1,1nr -k2,2n | cut -f2
}

# Whether a pattern matches a text: 0 when it does, 1 when it does not, more when it cannot be checked, for example because the
# pattern is not valid.
records_matches() { [[ $1 =~ $2 ]]; }
records_pattern() { # name pattern
    local how=0
    [[ -n $2 ]] || return 0
    records_matches "" "$2" || how=$?
    ((how <= 1)) || records_list_error "$1 is not a valid pattern: $2"
}
records_pattern RUN_TESTS_FILTER "$filter"
records_pattern RUN_TESTS_EXCLUDE "$exclude"

# Whether a text is the number of a line in the command list (a blank line has one too).
records_number() {
    local total=${#commands[@]}
    [[ $1 =~ ^[1-9][0-9]*$ ]] && ((${#1} <= ${#total} && $1 <= total))
}
# The last command of a pipeline that selects or orders the commands: prints all its input, and then "." (a command substitution
# would remove newlines at the end). It fails when the input has a NUL byte, which bash cannot keep, and when read reports more
# than the end of its input. It reads all of a valid input before it prints anything, so it closes no pipe early, unless an
# error or a signal ends it or its read early (general knowledge). pipefail (set above, whatever the caller has) makes the
# pipeline fail when any command in it fails, and the caller checks that one status. With errexit, each of these errors still
# fails.
# (Bash can report a read error as the end of the input. When that loses or changes a number or the last newline, the checks
# below find it. When all of the valid text has arrived before the error, it may not be reported, but no command is lost.)
records_text() {
    # (TMOUT=0 is no time limit: the caller's TMOUT would be one for read. Unless an inherited function replaces a builtin used
    # here (general knowledge), no tool gets this value.)
    local text='' how=0 TMOUT=0
    IFS= read -r -d '' text || how=$?
    if ((how != 1)); then
        if ((how == 0)); then
            echo "run-tests: a step that selects or orders the commands printed a NUL byte" >&2
        else
            echo "run-tests: what a step that selects or orders the commands printed could not be read (status $how)" >&2
        fi
        return 1
    fi
    printf '%s.' "$text"
}
# Sets records_lines to the lines of a text from records_text, exactly as they are: nothing is expanded or split into words.
# The status is 1 when the last line does not end with a newline (or there is none).
records_lines=()
records_split() { # text
    local rest=$1
    records_lines=()
    [[ $rest == *$'\n.' ]] || return 1
    rest=${rest%.}
    while [[ -n $rest ]]; do
        records_lines+=("${rest%%$'\n'*}")
        rest=${rest#*$'\n'}
    done
}
# Sets records_selected to the selected commands' numbers, in the order from the order step, before the commands that wait for
# test-self-hosted.sh are set apart. The status of each pipeline here is checked. Each command that the patterns choose must be
# in what follows exactly once (with shards, each one that the shard step gives), and nothing else may be. Before the commands
# are ordered, their numbers must also be in the order of the list.
# Errors that end with 0 can be missed, for example: a shard step that gives a wrong choice with the right count, in the order
# of the list, and an ordering that gives the right numbers in a wrong order. That order loses no command, but it can change
# when each one runs.
records_selected=()
records_select() {
    local n command group reason matched lines=() chosen=() taken=() count=0 last=0 wanted listed numbers ordered
    for ((n = 1; n <= ${#commands[@]}; n++)); do
        command=${commands[n-1]}
        [[ -z $command ]] && continue
        if [[ -n $filter ]]; then
            matched=0
            records_matches "$command" "$filter" || matched=$?
            ((matched <= 1)) || { records_list_error "RUN_TESTS_FILTER could not be checked against command $n"; return; }
            ((matched == 0)) || continue
        fi
        if [[ -n $exclude ]]; then
            matched=0
            records_matches "$command" "$exclude" || matched=$?
            ((matched <= 1)) || { records_list_error "RUN_TESTS_EXCLUDE could not be checked against command $n"; return; }
            ((matched == 1)) || continue
        fi
        # The third column is 1 for what must run in the same shard as test-self-hosted.sh (it and the commands that wait for it).
        reason=$(serial_reason "$command") ||
            { records_list_error "cannot tell whether command $n has to wait for test-self-hosted.sh: $command"; return; }
        group=0
        if [[ $command == *tools/test-self-hosted.sh* || -n $reason ]]; then group=1; fi
        lines+=("$n"$'\t'"$command"$'\t'"$group")
        chosen[n]=1
    done
    ((${#lines[@]} > 0)) || return 0
    listed=$(printf '%s\n' "${lines[@]}" | shard_filter "${#lines[@]}" | records_text) ||
        { records_list_error "the selected commands could not be read or split into shards"; return; }
    [[ $listed == *$'\n.' ]] || { records_list_error "the selected commands do not end with a newline"; return; }
    listed=${listed%$'\n.'}
    wanted=${#lines[@]}
    if ((shard_count > 1)); then
        # (The last line has the count. What is before it is the shard.)
        wanted=${listed##*$'\n'}
        [[ $wanted =~ ^end$'\t'(0|[1-9][0-9]*)$ ]] || { records_list_error "the shard's commands are not complete"; return; }
        wanted=${BASH_REMATCH[1]}
        if [[ $listed == *$'\n'* ]]; then listed=${listed%$'\n'*}; else listed=; fi
        [[ -n $listed || $wanted != 0 ]] || return 0
    fi
    [[ -n $listed ]] || { records_list_error "the selected commands were lost"; return; }
    numbers=$(printf '%s\n' "$listed" | cut -f1 | records_text) ||
        { records_list_error "the numbers of the selected commands could not be read"; return; }
    records_split "$numbers" || { records_list_error "the numbers of the selected commands do not end with a newline"; return; }
    for n in "${records_lines[@]}"; do
        if ! records_number "$n" || [[ -z ${chosen[n]:-} || -n ${taken[n]:-} ]]; then
            records_list_error "a command number is unknown, repeated or not selected: '$n'"
            return
        fi
        ((n > last)) || { records_list_error "the numbers of the selected commands are not in the order of the list: $n after $last"; return; }
        last=$n
        taken[n]=listed
        count=$((count + 1))
    done
    [[ $count == "$wanted" ]] || { records_list_error "$count of $wanted selected commands were left"; return; }
    ordered=$(printf '%s\n' "$listed" | order | records_text) || { records_list_error "the selected commands could not be ordered"; return; }
    records_split "$ordered" || { records_list_error "the ordered command numbers do not end with a newline"; return; }
    for n in "${records_lines[@]}"; do
        if ! records_number "$n" || [[ ${taken[n]:-} != listed ]]; then
            records_list_error "ordering gave a command number that is unknown, repeated or not selected: '$n'"
            return
        fi
        taken[n]=ordered
        records_selected+=("$n")
    done
    ((${#records_selected[@]} == count)) || records_list_error "ordering left ${#records_selected[@]} of $count selected commands"
}
((records_list_errors > 0)) || records_select
((records_list_errors == 0)) || records_stop "the command list is not valid or complete ($records_list_errors error(s) above), so nothing was run"

parallel=()
serial=()
for n in ${records_selected[@]+"${records_selected[@]}"}; do
    command=${commands[n-1]}
    records_reason=$(serial_reason "$command") ||
        records_stop "cannot tell whether command $n has to wait for test-self-hosted.sh, so nothing was run: $command"
    if [[ -n $records_reason ]]; then
        serial+=("$n")
    else
        parallel+=("$n")
    fi
done

# RUN_TESTS_LIST=1: print the numbers of the selected commands, one per line (the parallel ones, then the ones waiting for test-self-hosted.sh), and stop.
if [[ -n ${RUN_TESTS_LIST:-} ]]; then
    printf '%s\n' ${parallel[@]+"${parallel[@]}"} ${serial[@]+"${serial[@]}"} || records_stop "cannot print the selected commands"
    exit 0
fi
((${#records_selected[@]} > 0)) || records_stop "no command was selected, so there are no test results"

# The playground test runs two release builds of the browser compiler at once (the second stopping at its module text outside release mode), and the
# editor stress requests can use parallel marking. Reserve slots for some
# of that internal work when the suite is already oversubscribed.
source "$project_root/tools/suite-wall-limit.sh"
suite_cpus=$(suite_cpu_count "$jobs")
command_slots=()
if [[ $suite_cpus =~ ^[1-9][0-9]*$ ]] && ((jobs > suite_cpus)); then
    for n in ${parallel[@]+"${parallel[@]}"} ${serial[@]+"${serial[@]}"}; do
        case ${commands[n-1]} in
            *tools/test-playground-build.sh*) slots=3 ;;
            *tools/test-image-identity.sh*) slots=3 ;;   # three compiler-sized builds at once
            *tools/test-analysis-gc-stress.sh*) slots=2 ;;
            *tools/test-analysis-check.sh*) slots=3 ;;   # the service and its driver hold about 5 GB of the suite's 16 GB limit
            *) continue ;;
        esac
        if ((slots > jobs)); then slots=$jobs; fi
        command_slots[n]=$slots
        printf 'suite: %s CPUs, reserving %s of %s slots for %s\n' \
            "$suite_cpus" "$slots" "$jobs" "${commands[n-1]}"
    done
fi

running_pids=()
running_ns=()
running_slots=0
failed=0
passed=0
records_started=()    # [n]: 1 once the runner went on to start a process for command n (that does not show that it started)
records_rows=()       # [n]: its row of results.tsv
records_failures=()   # the lines of failures.txt
started_at=$(seconds_now) || records_error "cannot read the time the run started"

# Goes on to start a process for command n in the background. It tries to leave "<status> <seconds> <CPU seconds>" in
# <output>/<n>.done when it ends. It ends with another status than 0 when it finds that a required step around the command
# failed, such as setting up its log and input. When that one fails, the command is not started, and a record that is written
# whole has "not-started" in place of a status, so the runner refuses it. (There can also be no record: see above. Its CPU
# seconds, and the lists of fast builds and allowed network use, are not required.)
start() { # n
    local n=$1 command
    command=${commands[n-1]}
    [[ -z ${records_started[n]:-} ]] || records_error "the runner went on to start command $n more than once: $command"
    records_started[n]=1
    (
        records_bad=0
        records_known=''   # what is known of the command's status, once it has ended
        records_told=''    # what was last printed of it
        # Prints what is known of the command's status when a required step has failed, before or after the command, because its
        # record can be missing or not valid. It makes no result. (A print that fails is tried again only with the next call.)
        records_tell() {
            if ((records_bad)) && [[ $records_known != "$records_told" ]]; then
                if printf 'run-tests: INCOMPLETE: command %s %s; its record is incomplete\n' "$n" "$records_known" >&2; then
                    records_told=$records_known
                fi
            fi
            return 0
        }
        records_step_failed() {
            records_bad=1
            records_tell
            printf 'run-tests: INCOMPLETE: command %s: %s\n' "$n" "$1" >&2
            return 0
        }
        begin=$(seconds_now) && [[ -n $begin ]] || records_step_failed "cannot read its start time"
        fast_builds=
        if [[ -z ${RUN_TESTS_FULL:-} && $command =~ (test-[[:alnum:]-]+) ]] &&
            grep -qx "${BASH_REMATCH[1]}" "$project_root/tools/test-fast-builds.txt"; then
            fast_builds=1
        fi
        # The network guard: gh, curl and wget refuse anything beyond file:// and the loopback host
        # (tools/lib/net-guard/curl), unless tools/test-network-allowed.txt names the command's script.
        # A guard already on PATH (this runner run by a test under another runner) is taken off first, so only this
        # runner's guard and list decide.
        unguarded_path=
        IFS=: read -r -a path_entries <<<"$PATH"
        for entry in "${path_entries[@]}"; do
            [[ $entry == */tools/lib/net-guard || $entry == */tools/lib/net-guard/ ]] ||
                unguarded_path=${unguarded_path:+$unguarded_path:}$entry
        done
        guard_path=$project_root/tools/lib/net-guard:$unguarded_path
        network_log=$output/$n.network
        # (When it cannot be made or emptied, what is in it can be from before, so it is not used for this command's status.
        # This is true and not :, which is a special builtin. In POSIX mode, a redirection that fails on one of those can end
        # the shell before the || is reached, and then there would be no record.)
        records_network=1
        true >"$network_log" || { records_network=0; records_step_failed "cannot make or empty its network log"; }
        if [[ $command =~ (tools/test-[[:alnum:]-]+\.sh) ]] &&
            awk '!/^#/ { print $1 }' "$project_root/tools/test-network-allowed.txt" | grep -xF "${BASH_REMATCH[1]}" >/dev/null; then
            guard_path=$unguarded_path
        fi
        # The log and the input are for the whole group. When bash cannot set them up, it does not enter the group, there is no
        # status of the command, and records_ran stays 0 if the shell goes on. (See above for what this does not show, and for
        # what else can be printed in the log.)
        records_ran=0
        {
            records_ran=1
            # A fresh shell's second times line counts only the command and its waited descendants.
            PATH=$guard_path ABLA_NET_GUARD_LOG=$network_log ABLA_TEST_FAST_BUILDS=$fast_builds bash -c '
                command_status=0
                bash -c "$1" || command_status=$?
                if ! { times; } >| "$2" || ! cpu=$(LC_ALL=C awk "$3" "$2") || ! printf "%s\n" "$cpu" >| "$2"; then
                    printf "run-tests: cannot record the CPU seconds in %s\n" "$2" >&2
                fi
                exit "$command_status"
            ' _ "$command" "$output/$n.cpu" '
                NR == 2 {
                    for (i = 1; i <= 2; i++) {
                        split($i, part, /[ms]/)
                        sub(/,/, ".", part[2])
                        seconds += 60 * part[1] + part[2]
                    }
                    printf "%.1f\n", seconds
                }
            '
            status=$?
        } >"$output/$n.log" 2>&1 </dev/null
        if ((records_ran)); then
            records_known="exited $status"
            records_tell
            # When its network log could be made or emptied above and has text here, the command fails (exit 97), even when the
            # test swallowed the error.
            if ((records_network)) && [[ -s $network_log ]]; then
                records_known="exited $status, and its refused network call makes its status 97"
                status=97
                records_tell
                { echo "run-tests: this command reached for the network (refused; tools/lib/net-guard/curl):" && cat "$network_log"; } \
                    >>"$output/$n.log" || records_step_failed "cannot add its refused network calls to its log"
            fi
            records_result=$status
        else
            records_result=not-started   # (never a valid status: a valid one is only digits)
            records_step_failed "not started, because its log or input could not be set up"
        fi
        rm -f "${network_log:?}" || records_step_failed "cannot remove its network log"
        end=$(seconds_now) && [[ -n $end ]] || records_step_failed "cannot read its end time"
        # The CPU seconds never decide whether a command passes. When no valid text is read here, the value is 0, and that is no
        # error.
        cpu=$(cat "$output/$n.cpu" 2>/dev/null || echo 0)
        rm -f "${output:?}/${n:?}.cpu"
        [[ $cpu =~ ^(0|[1-9][0-9]*)[.,][0-9]$ ]] || cpu=0
        seconds=$(awk -v b="$begin" -v e="$end" 'BEGIN { printf "%.1f", e - b }') &&
            [[ $seconds =~ ^-?(0|[1-9][0-9]*)[.,][0-9]$ ]] || records_step_failed "cannot work out its time"
        # (The move is tried even when the record could not be written whole. If a file is then at <n>.done, the runner reads
        # it. A record that is not whole is refused, and this process ends with another status than 0. If nothing is there,
        # the run can wait forever.)
        printf '%s %s %s\n' "$records_result" "$seconds" "$cpu" >"$output/$n.done.next" || records_step_failed "cannot write its record"
        mv -f "$output/$n.done.next" "$output/$n.done" || records_step_failed "cannot move its record into place"
        exit "$records_bad"
    ) &
    running_pids+=("$!")
    running_ns+=("$n")
    running_slots=$((running_slots + ${command_slots[n]:-1}))
}

# Handles each command whose record it finds, and keeps the others as running. A valid record is one whole line, "<status 0-255>
# <seconds> <CPU seconds>", read afresh for each command. A failing status in a valid record that was read is kept in memory and
# reported here, if it can be printed. Without one, only the command's own process can tell its status (records_tell). If a
# valid record is changed or removed before it is read, its status can be unknown. A pass also needs wait to give 0 for that
# process. A pass that cannot be relied on is an error and does not count. Its row is not saved, but a row whose save failed
# can be left in part or in full. (wait knows a process only by its ID. bash can lose its status, so a valid run can fail. If
# the ID was used again, wait can give another process's status and hide this one's.)
reap() {
    local index pids=() ns=() n status seconds cpu command record more waited trusted row
    # (The numbers as "%.1f" writes them, with the decimal mark that the tool used: a time can be negative when the clock
    # moves back, and the CPU seconds are a plain 0 when no valid text was read.)
    local form='^(0|[1-9][0-9]?[0-9]?) (-?(0|[1-9][0-9]*)[.,][0-9]) (0|(0|[1-9][0-9]*)[.,][0-9])$' mark
    ((${#running_ns[@]} > 0)) || return 0
    for index in "${!running_ns[@]}"; do
        n=${running_ns[$index]}
        if [[ -f $output/$n.done ]]; then
            waited=0
            wait "${running_pids[$index]}" 2>/dev/null || waited=$?
            running_slots=$((running_slots - ${command_slots[n]:-1}))
            command=${commands[n-1]}
            status='' seconds='' cpu='' record='' more='' row='' trusted=1
            if { IFS= read -r record && ! IFS= read -r more && [[ -z $more ]]; } <"$output/$n.done" &&
                [[ $record =~ $form ]] && ((BASH_REMATCH[1] <= 255)); then
                status=${BASH_REMATCH[1]} seconds=${BASH_REMATCH[2]} cpu=${BASH_REMATCH[4]}
            else
                records_error "command $n has no valid record (its process ended with $waited, log $output/$n.log): $command"
                trusted=0
            fi
            if [[ -n $status && $waited != 0 ]]; then
                records_error "command $n recorded status $status, but its process ended with $waited (bash can also lose that status in a valid run): $command"
                trusted=0
            fi
            rm -f "${output:?}/${n:?}.done" || { records_error "cannot remove the record of command $n (status ${status:-unknown}): $command"; trusted=0; }
            if [[ -n ${records_rows[n]:-} ]]; then
                records_error "command $n has more than one result (this one has status ${status:-unknown}): $command"
                trusted=0
            elif [[ -n $status ]] && ((trusted || status != 0)); then
                printf -v row '%s\t%s\t%s\t%s\t%s' "$n" "$status" "$seconds" "$command" "$cpu"
                if printf '%s\n' "$row" >>"$output/results.tsv"; then
                    records_rows[n]=$row
                else
                    records_error "cannot save the result of command $n (status $status): $command"
                    trusted=0
                fi
            fi
            mark=
            ((records_bad_count == 0)) || mark='INCOMPLETE '
            if [[ $status == 0 ]] && ((trusted)); then
                passed=$((passed + 1))
                printf '%sPASS %6ss %7scpu  %s\n' "$mark" "$seconds" "$cpu" "$command" ||
                    records_error "cannot print the result of command $n"
            elif [[ -n $status && $status != 0 ]]; then
                failed=$((failed + 1))
                printf '%sFAIL %6ss  %s (exit %s, log %s)\n' "$mark" "$seconds" "$command" "$status" "$output/$n.log" ||
                    records_error "cannot print the result of command $n (status $status)"
                printf -v row '%s\t%s\t%s' "$n" "$status" "$command"
                records_failures+=("$row")
                printf '%s\n' "$row" >>"$output/failures.txt" || records_error "cannot save the failure of command $n (status $status): $command"
            fi
        else
            pids+=("${running_pids[$index]}")
            ns+=("$n")
        fi
    done
    running_pids=(${pids[@]+"${pids[@]}"})
    running_ns=(${ns[@]+"${ns[@]}"})
}

stop() {
    local pid
    for pid in ${running_pids[@]+"${running_pids[@]}"}; do
        pkill -TERM -P "$pid" 2>/dev/null
        kill -TERM "$pid" 2>/dev/null
    done
    exit 130
}
trap stop INT TERM

# Whether test-self-hosted.sh is still to run or running (run_all's `pending`).
self_hosted_active() {
    local n
    for n in ${pending[@]+"${pending[@]}"} ${running_ns[@]+"${running_ns[@]}"}; do
        [[ ${self_hosted_commands[n]:-} == 1 ]] && return 0
    done
    return 1
}

# Runs the given commands, at most `limit` at a time.
run_all() { # limit n...
    local limit=$1
    shift
    local pending=("$@") free next
    while ((${#pending[@]} > 0 || ${#running_ns[@]} > 0 || ${#serial[@]} > 0)); do
        reap
        if ((${#serial[@]} > 0)) && ! self_hosted_active; then
            # They are short (a minute together) and have waited: ahead of what is left, not behind it.
            pending=("${serial[@]}" ${pending[@]+"${pending[@]}"})
            serial=()
        fi
        while ((${#pending[@]} > 0 && running_slots < limit)); do
            next=${pending[0]}
            ((running_slots + ${command_slots[next]:-1} <= limit)) || break
            if ((${#running_ns[@]} > 0 && min_free > 0)); then
                free=$(free_percent)
                ((free >= min_free)) || break
            fi
            start "$next"
            pending=(${pending[@]+"${pending[@]:1}"})
        done
        ((${#running_ns[@]} > 0)) && sleep 0.2
    done
}

echo "running ${#parallel[@]} commands, $jobs at a time, and ${#serial[@]} once test-self-hosted.sh ends ($output)"
run_all "$jobs" ${parallel[@]+"${parallel[@]}"}

# Compares a saved file at the end, but refuses it when it is a link at that moment. (It does not look for links in the path
# or for hard links, and it can miss later changes.)
records_final() { # file text comparison...
    if [[ -L $1 ]]; then
        records_error "$1 is a link, so it was not compared"
    else
        records_compare records_error "${@:2}"
    fi
}
# The runner went on to start a process for every selected command, each command has exactly one result, and the saved files
# hold exactly the results above. (The first of these does not show that a process or its command started. A command without
# a result is an error of its own.)
records_check() {
    local n left
    for n in "${records_selected[@]}"; do
        [[ -n ${records_started[n]:-} ]] || records_error "the runner did not go on to start command $n: ${commands[n-1]}"
        [[ -n ${records_rows[n]:-} ]] || records_error "command $n has no saved result: ${commands[n-1]}"
    done
    ((${#records_rows[@]} == ${#records_selected[@]} && passed + failed == ${#records_selected[@]} && ${#records_failures[@]} == failed)) ||
        records_error "${#records_selected[@]} commands were selected, but there are ${#records_rows[@]} results, $passed passes and $failed failures"
    if ((${#records_rows[@]} > 0)); then
        sort -n -o "$output/results.tsv" "$output/results.tsv" || records_error "cannot sort $output/results.tsv"
        records_final "$output/results.tsv" "$output/results.tsv does not hold exactly the results of this run" \
            records_same "$output/results.tsv" "${records_rows[@]}"
    fi
    if ((${#records_failures[@]} > 0)); then
        records_final "$output/failures.txt" "$output/failures.txt does not hold exactly the failures of this run" \
            records_same "$output/failures.txt" "${records_failures[@]}"
    elif [[ -e $output/failures.txt || -L $output/failures.txt ]]; then
        records_error "$output/failures.txt is there, but no command failed"
    fi
    # (In a subshell, with its own glob settings: the caller's could hide a name or end the check. A directory that cannot be
    # listed looks as if it had no such name: that error is not found. Only names of the form below are records, with a number
    # that has no 0 in front, also when it is not that of a selected command. With nocaseglob and nocasematch on, N.DONE would
    # be one as well.)
    (
        shopt -u failglob nullglob nocaseglob nocasematch
        set +f
        unset GLOBIGNORE
        for left in "$output"/*.done "$output"/*.done.next; do
            [[ ${left##*/} =~ ^[1-9][0-9]*[.]done([.]next)?$ ]] || continue
            [[ ! -e $left && ! -L $left ]] || { printf 'run-tests: INCOMPLETE: a record is left over: %s\n' "$left" >&2; exit 1; }
        done
        exit 0
    ) || records_error "there are records in $output that should not be there, or the check for them failed"
    records_final "$output/commands.txt" "the command list changed during the run: $output/commands.txt" records_list_matches ""
}
records_check
records_ended=$(seconds_now) || records_error "cannot read the time the run ended"
elapsed=$(awk -v b="$started_at" -v e="$records_ended" 'BEGIN { printf "%d", e - b }') && [[ $elapsed =~ ^-?[0-9]+$ ]] ||
    records_error "cannot work out how long the run took"
# Not when RUN_TESTS_FILTER, RUN_TESTS_EXCLUDE, RUN_TESTS_COMMANDS (make test-quick sets it when it starts this runner) or
# RUN_TESTS_SHARD is not empty. Such a run can have only some of the commands, so a later run that uses this history could have
# no times to order the others by.
# (After an error counted before this point, the history is not updated here. An update that fails can have changed part or all
# of it. The total can be printed only after this step. If that print fails, a history that was updated here stays updated.)
if ((records_bad_count == 0)) &&
    [[ -z $filter && -z $exclude && -z ${RUN_TESTS_COMMANDS:-} && -z ${RUN_TESTS_SHARD:-} && -s $output/results.tsv ]]; then
    if ! records_history_folder=$(dirname "$history_file"); then
        records_error "cannot find the directory of the history $history_file"
    else
        { mkdir -p "$records_history_folder" && cp "$output/results.tsv" "$history_file"; } ||
            records_error "cannot update the history $history_file"
    fi
fi

# The failures whose valid records were read, from this run's memory, so that failures.txt cannot hide one. This is extra
# detail, which the FAIL lines and the total do not need: its own errors are not checked. (It does not use read, for which the
# caller's TMOUT would be a time limit. As with read and a tab as IFS, tabs at the start and end of a command are not shown.)
records_show_failures() {
    local n status command row
    for row in ${records_failures[@]+"${records_failures[@]}"}; do
        n=${row%%$'\t'*}
        row=${row#*$'\t'}
        status=${row%%$'\t'*}
        command=${row#*$'\t'}
        while [[ $command == $'\t'* ]]; do command=${command#$'\t'}; done
        while [[ $command == *$'\t' ]]; do command=${command%$'\t'}; done
        echo "--- FAIL (exit $status) $command: $output/$n.log"
        tail -n 5 "$output/$n.log"
    done
}

# Marks the results that an incomplete run saved, on a line of its own, even after a row that was cut off. (Only plain files
# that are there when it looks: it follows no link that it sees. A file that cannot be marked can be left without a mark, or
# with part or all of one.)
records_mark() {
    local file
    for file in "$output/results.tsv" "$output/failures.txt"; do
        [[ -e $file || -L $file ]] || continue
        { [[ -f $file && ! -L $file ]] && printf '\nINCOMPLETE: not a test result\n' >>"$file"; } || records_error "cannot mark $file as incomplete"
    done
}

# Advisory only. A partial run has its own error report.
if ((records_bad_count == 0)) && [[ -f $project_root/tools/suite-skips.awk ]]; then
    logs=()
    for n in "${records_selected[@]}"; do
        file=$output/$n.log
        [[ -f $file && ! -L $file ]] && logs+=("$file")
    done
    LC_ALL=C awk -f "$project_root/tools/suite-skips.awk" "$project_root/tools/expected-skips.tsv" \
        "$output/results.tsv" "${logs[@]}" >&2 || echo "WARNING: cannot summarize gate skips" >&2 || :
fi

# The total is printed after the checks above and any update of the history. In a complete run, details of failures follow it.
# Printing the total can fail too, so a total without exit status 0 is no pass.
if ((records_bad_count == 0)); then
    { echo && echo "$passed passed, $failed failed in ${elapsed}s (JOBS=$jobs)"; } || records_error "cannot print the total"
fi
if ((records_bad_count > 0)); then
    records_mark
    echo
    echo "INCOMPLETE: no PASS or FAIL line above or below is part of a complete test result"
    records_show_failures
    records_stop "INCOMPLETE, not a test result: $records_bad_count record error(s) above, $failed failure(s) with a valid record (a message above can show others), ${#records_selected[@]} selected"
fi
if [[ $failed -gt 0 ]]; then
    records_show_failures
    exit 1
fi
