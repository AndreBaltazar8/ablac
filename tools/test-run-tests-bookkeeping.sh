#!/usr/bin/env bash
# tools/run-tests.sh's own files around a command must never decide its verdict in silence. A command's CPU seconds go to
# <output>/<n>.cpu; when that file cannot be written the runner used to exit 1 with no word, so a passing test showed as
# "FAIL (exit 1)" after its last "ok". It now says why in the command's log and keeps the command's own status.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
work=$(mktemp -d "${TMPDIR:-/tmp}/run-tests-bookkeeping.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
fail() { printf 'run-tests bookkeeping: %s\n' "$1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }

# Command 1 passes but leaves a directory where its CPU seconds go; command 2 fails the same way with its own status.
cat > "$work/commands" <<EOF
mkdir $work/out/1.cpu && echo first ok
mkdir $work/out/2.cpu && exit 3
EOF
status=0
JOBS=1 RUN_TESTS_MIN_FREE=0 RUN_TESTS_LIST= RUN_TESTS_SHARD= RUN_TESTS_FILTER= RUN_TESTS_EXCLUDE= \
    RUN_TESTS_OUTPUT=$work/out RUN_TESTS_COMMANDS=$work/commands RUN_TESTS_HISTORY=$work/none \
    timeout 120 tools/run-tests.sh "$compiler" > "$work/runner.log" 2>&1 || status=$?
[[ $status == 1 ]] || fail "the runner exited $status, not 1 (one command fails)" "$work/runner.log"
result() { awk -F'\t' -v n="$1" '$1 == n { print $2 }' "$work/out/results.tsv"; }
[[ $(result 1) == 0 ]] || fail "a passing command whose CPU file could not be written was not a pass: $(cat "$work/out/results.tsv")"
[[ $(result 2) == 3 ]] || fail "a failing command lost its own status 3: $(cat "$work/out/results.tsv")"
for n in 1 2; do
    grep -F "run-tests: cannot record the CPU seconds in $work/out/$n.cpu" "$work/out/$n.log" > /dev/null ||
        fail "command $n's log does not say why its CPU seconds were not recorded" "$work/out/$n.log"
done
echo 'run-tests bookkeeping: a CPU file that cannot be written is named in the log and leaves the command its status'

cat > "$work/skips" <<'CASES'
echo '0 skipped'
echo 'skipped (no static LLVM: optional)' # tools/test-static-compiler.sh
echo 'skipped (new reason)' # tools/test-static-compiler.sh
echo 'runs skipped (Wine is not installed)' # tools/test-windows-programs.sh
CASES
JOBS=1 RUN_TESTS_MIN_FREE=0 RUN_TESTS_LIST= RUN_TESTS_SHARD= RUN_TESTS_FILTER= RUN_TESTS_EXCLUDE= \
    RUN_TESTS_OUTPUT=$work/summary RUN_TESTS_COMMANDS=$work/skips RUN_TESTS_HISTORY=$work/none \
    timeout 120 tools/run-tests.sh "$compiler" > "$work/summary.log" 2>&1 || fail 'a warning changed the verdict' "$work/summary.log"
for match in 'expected skips (static LLVM inputs absent, 1 command): test-static-compiler.sh(2.log:1)' \
    'WARNING: unexpected skips (unlisted reason, 1 command): test-static-compiler.sh(3.log:1)' \
    'WARNING: unexpected skips (Wine unavailable, 1 command): test-windows-programs.sh(4.log:1)' '4 passed, 0 failed'; do
    grep -F "$match" "$work/summary.log" >/dev/null || fail "missing $match" "$work/summary.log"
done
! grep -F '(1.log:' "$work/summary.log" >/dev/null || fail 'counted zero as an omission'

# The cases below run a copy of run-tests.sh, in this test's own directory, on made-up commands, so its results, cache stamp and
# history are there too. Fake tools on a case's own PATH make some of the errors. Only exit status 0 from this whole file means
# that everything passed: the line above is only about the checks before it.
# A fake tool allows only the calls that its case plans, and each of them once in each run. After it has checked its arguments, a
# call claims its mark (see records_fake). A call that is not allowed adds a line to the file "unexpected" and ends with 99, and
# the case fails when that file is there (F1 to F26 have some of the limits).
# To keep failglob, noglob, noclobber and a relative TMPDIR of this shell from changing these cases, its code here uses no
# pathname patterns, here-documents or here-strings. It creates each of its files once, with an absolute path.
#
# Not covered: gaps, limits and unsupported setups found so far. They are what no case below shows, what its checks do not see,
# and what is not supported. This list may be incomplete: something that is not in it is not proved to be covered.
# What the list says about the code and its checks comes from reading them. The code does not prove what the list says that
# bash, other tools, file systems, signals or other parts of the system do, or any result that depends on that. All of that is
# general knowledge, unless its item says that it is not shown, not known or not measured. [known] marks only some of that
# general knowledge. The rest is not proved by the code either. [runner] is before a limit of run-tests.sh itself. Its comments
# have more of them. (The labels are not all in order.)
# List and selection:
#  L1  A newline inside a list item. It needs a bash and locale where read keeps one [known]. No safe input for each one is known.
#      Whether a pattern finds a newline next to bytes that are not valid characters depends on bash and the locale [known].
#  L2  The check of the filter's status for each command. (The patterns that are not valid are refused before it.)
#  L3  The same check for the exclusion, which is separate code.
#  L4  A serial_reason that fails in the selection.
#  L5  A serial_reason that fails when the start lists are made.
#  L6  A command that the shard step puts in no shard.
#  L23 A shard step that gets more lines than it expects.
#  L7  A read status above 1 in records_text.
#  L8  A read error in records_text that bash reports as the end of the input [known]. [runner] After all of the valid text has
#      arrived, it may not be reported.
#  L9  The status of cut -f1,2, the last step of the shard's pipeline. (With pipefail, its failure is one of the pipeline
#      [known]. The run then stops with 2 before a command starts, in list mode too.) This is only about its status.
#  L10 The check of a command number's length. Without it, how bash's arithmetic overflows decides [known]. No case is known
#      that would fail on each bash without it. The numbers 7 and 01 and the empty line do not test it.
#  L11 The check $1 <= total on its own. A larger number is also refused by `chosen` before the order step, and by `taken` after.
#  L12 [runner] A shard step that ends with 0 and gives a wrong choice with the right count, in the order of the list.
#  L13 [runner] A shard step that ends with 0 and gives the right numbers with the wrong command text. That can change the order.
#  L14 [runner] An order step that ends with 0 and gives the right numbers in a wrong order.
#  L15 [runner] Another helper that ends with 0 and gives a wrong result that looks valid.
#  L16 [runner] Commands with tabs can be split wrongly by the steps that shard and order them.
#  L17 TMOUT in the selection.
#  L18 [runner] An inherited function named local, read, echo, printf or return, if bash uses it in records_text, can start a
#      program that gets its TMOUT=0 [known]. For return, that also depends on POSIX mode [known].
#  L19 [runner] bash 3.2 may refuse other control characters in the list. That is not shown.
#  L20 A times file that awk reports an error about. [runner] One that awk reads as missing is optional [known].
#  L24 An order that uses rows of tools/test-times.tsv.
#  L27 An order that uses the saved default history.
#  L25 A split that uses rows of tools/test-times.tsv.
#  L26 A split with a RUN_TESTS_FULL that is not empty, with a release table, or with both.
#  L21 In the case that gives 2 and then 1, a late check of that order would make a cut -f2 that is not planned. The case shows
#      this reason only if that cut starts.
#  L22 It also needs the line of that cut in "unexpected" to be written. The awk and sort of that step can overlap the cut [known].
# Messages and signals:
#  M1  Which error ended each of the 16 runs of records_message that cannot print a message. The checks, such as that of the
#      status, and of the mark for the two with cut, do not show it. A link to nothing at 1.log is not found [known].
#  M17 An error message before commands start that cannot be printed, without errexit.
#  M20 With errexit, any error before commands start but the eight of records_message, when its message cannot be printed.
#  M21 With errexit, any error before commands start but the eight of records_message, when its message can be printed,
#      except the errors of records_cut in list mode.
#  M2  A message of records_error that cannot be printed, with errexit or not.
#  M3  A message of a command's process that cannot be printed, with errexit or not. [runner] Each one can be lost.
#  M4  The second message of a command's process, when a refused call makes its status 97. It matters alone only when an earlier
#      step failed and no later one does. The case where the log cannot be added to prints that text from the failed step.
#  M5  SIGPIPE or another signal from a failed print [known]. [runner] It can end the runner [known].
#  M6  INT.
#  M7  TERM.
#  M8  INT or TERM when it was ignored at the start. [runner] Its trap then has no effect [known].
#  M9  INT or TERM while a foreground command runs. [runner] bash can wait for that command before the trap [known].
#  M10 [runner] An output error that bash does not report [known].
#  M11 A list mode print that fails.
#  M12 A PASS line that cannot be printed.
#  M13 A FAIL line that cannot be printed.
#  M14 A total that cannot be printed, with or without a history that was updated before it.
#  M15 The details of failures when they cannot be printed. [runner] Their errors are not checked.
#  M16 [runner] Errors in printing the INCOMPLETE line before the details are not checked.
#  M18 The last INCOMPLETE line, when it cannot be printed.
#  M19 [runner] An error in printing the blank line before the INCOMPLETE line of M16 is not checked.
# Setup and the environment:
#  S1  Finding the project. [runner] Its dirname and the cd there are not checked.
#  S2  The number of CPUs when JOBS is not set. [runner] Text that is not valid is refused, but a valid wrong number is used.
#  S3  [runner] The cksum and the reads that decide whether the cache is removed are not checked.
#  S4  A cache that cannot be removed. [runner] That is not checked.
#  S5  A stamp that cannot be written. [runner] That is not checked. (The test checks that the stamp is the checksum, but only
#      around the noclobber case.)
#  S6  suite-wall-limit.sh that cannot be sourced. [runner] That is not checked.
#  S7  A missing suite-wall-limit.sh. [runner] That can end a POSIX-mode shell [known].
#  S8  Setting up the CPUs and the slots. [runner] A failed step there is not reported. Text that is not a valid number of CPUs
#      only means that no slots are reserved.
#  S9  The "suite:" lines. [runner] Errors in printing them are not checked.
#  S10 The "running" line. [runner] An error in printing it is not checked.
#  S11 A failed checked cd to the project, which gives 1 in both modes.
#  S12 An export of a name that is read-only. [runner] That is not checked. Nothing is claimed about it for every caller.
#  S13 A trap that fails. [runner] That is not checked. Nothing is claimed about it for every caller.
#  S14 [runner] The here-string that splits PATH in each command's process is not checked. If it fails, that process can end with
#      no record [known].
#  S15 [runner] The checks for cmp and ls look on PATH only, so an inherited function named cmp could be used instead of the tool
#      [known].
#  S16 [runner] The same for ls [known].
#  S17 A missing cmp.
#  S18 A missing ls.
#  S19 The :? guard of the output directory when it is emptied. On the paths that were read, nothing under S19 to S22 is empty.
#  S20 The :? guard of the network log.
#  S21 The two :? guards of the CPU file, for the output directory and the number.
#  S22 The same two for the record.
#  S23 [runner] An ls that prints nothing and ends with 0 for a directory that is not empty.
#  S24 [runner] A results directory that cannot be listed at the end, which looks as if no record was left over [known].
#  S25 [runner] A results directory that is a mount point. It can be partly removed before the run stops with 2 [known].
#  S26 [runner] A results directory that is a link and ends in /. Some of these are refused, perhaps after part was removed
#      [known].
#  S27 [runner] With errexit, a failure in one of S1, S2 and S4 to S10 can end the runner with a status that is not 0 and need
#      not be 2 [known].
#  S28 [runner] errexit in a normal run that goes on to start commands can end it early [known]. Final checks, last lines and
#      marks can then be missing. errexit can also end a command's process before it leaves its record [known]. The run can then
#      wait forever.
#  S29 allexport. [runner] Any child, also a tool that the runner uses, can get the new values of the runner's variables, and
#      its functions [known].
#  S30 A name that the caller exports. [runner] Any child can get its new value. That includes locals, records_ran, seconds (set
#      again after the command) and names that do not start with records_ [known].
#  S31 [runner] With S29 or S30, a large value can keep a tool from starting [known], so a valid run can end with 2.
#  S32 nullglob in the copied runner.
#  S33 nocaseglob in the copied runner. What it does at startup and in patterns depends on bash, and whether N.DONE and N.done
#      are two names depends on the file system [known].
#  S34 nocasematch in the copied runner, with the same limits.
#  S35 noglob in a valid run.
#  S36 GLOBIGNORE in a valid run.
#  S37 Whether each bash uses an inherited GLOBIGNORE.
#  S38 Whether each bash uses the inherited SHELLOPTS and BASHOPTS that cases set. bash 3.2 may not use BASHOPTS [known].
#  S39 Other settings of the copied runner.
# Starting a command, its log and its network log:
#  C1  /dev/null that cannot be opened. It is part of the same group as the log.
#  C2  Too few free file numbers for that group [known]. [runner] The command is then not started, and the run can end with 2.
#  C3  [runner] The shell around a command can print to its log, for example if the command is killed or fork fails [known].
#  C4  [runner] Lines of bash -x can go to that log [known].
#  C5  [runner] With a separate trace file (BASH_XTRACEFD), those lines can go there instead [known].
#  C6  A log or input that cannot be set up, with errexit. Whether the command's process then leaves a record depends on bash
#      [known]. [runner] The run can wait forever or the record can be refused, but it cannot end with 0.
#  C7  A log or input that cannot be set up, in POSIX mode.
#  C8  A log or input that cannot be set up, with bash -x on.
#  C9  A timing shell that is missing. [runner] That can look like a status of the command, such as 127 [known].
#  C10 A timing shell that cannot start. [runner] That can look like a status of the command, such as 126 [known].
#  C11 A command that the timing shell cannot start. [runner] This can look like status 127.
#  C12 [runner] Going on to start a process does not show that the process, timing shell or command started.
#  C13 The check that the runner went on to start each selected command. A missing result is another check, which has cases.
#  C14 A second start of a command.
#  C15 A second result for a command.
#  C16 A process that cannot start. [runner] A start error that bash does not report is not found [known].
#  C17 A process that leaves no record. [runner] The run can then wait forever.
#  C18 That records_ran=1 is the first step of its group. If it came after status=$?, no case would have to fail. Between the
#      timing shell and status=$?, it would change the saved status [known], and the earlier checks would fail first.
#  C19 The reset of records_ran. Without it, in the case where the log cannot be set up, set -u should end the process, and the
#      run should reach its time limit [known]. That needs a name that the caller did not export. Its use has a case.
#  C20 A value of records_ran that a command's process inherits. A new subshell does not show that an old value was cleared.
#  C21 That the command gets the same files 0, 1 and 2, and files from the caller, such as make's, are not replaced [known].
#  C22 That a command that was not started never gets 97. In the code, only the branch for a set records_ran has that status. In
#      the case where the log cannot be set up, the network log is empty, so the check that it is removed does not show this.
#  C23 POSIX mode when the network log cannot be made. (With : in place of true, that could end the shell [known].)
#  C24 A command that removes its network log. [runner] Its refused calls are then not seen.
#  C25 A command that empties its network log. [runner] Its refused calls are then not seen.
#  C26 [runner] A refused call with no text in that log when it is checked is not seen.
#  C27 [runner] If the process of a command that was not started ends early, it may not remove the network log or report that.
# Records and wait:
#  R1  A NUL byte in a record. [runner] bash can leave it out, so it may not be found [known].
#  R2  A read error in a record. [runner] One that looks like its end may not be found [known].
#  R3  [runner] When a valid record is changed or removed before it is read, its status can be unknown. (Cases change one, but
#      none removes one.)
#  R4  The limit of three digits for the status in a record. What a comparison with a number too large for bash's arithmetic
#      does is not known for each bash, so the comparison with 255 does not show that the limit is not needed.
#  R5  A status of 127 from wait, or any status but 0 and 1. The code refuses each one but 0.
#  R6  A status that bash loses [known]. [runner] A valid run can then fail. A status that bash wrongly gives as 0 is not found.
#  R7  A process ID that is used again [known]. [runner] wait can give another process's status, which can hide this one's error.
#  R8  A CPU file that cannot be removed. [runner] That is not checked.
#  R9  [runner] A valid CPU value that a command writes itself, when the timing shell cannot write its own.
#  R13 A CPU file that the timing shell can open, but not write or close.
#  R10 [runner] A row of results.tsv or failures.txt whose print failed can be left in part or in full [known].
#  R11 A record that cannot be written, with no file that mv can move, or one that cannot be moved at all. [runner] The run can
#      then wait forever.
#  R12 Which command ends first in the case where records are found in another order. The case only sets how they are found.
# The end of a run:
#  E1  The check of the counts of results, passes and failures on its own.
#  E2  An elapsed time that cannot be worked out.
#  E3  [runner] An elapsed time that is a valid number, but wrong.
#  E4  [runner] An empty start time of the run from a step that ends with 0.
#  E5  [runner] An empty end time of the run from a step that ends with 0.
#  E6  A mark that fails on a plain file.
#  E7  [runner] A mark whose print failed can be left in part or in full [known].
#  E8  A mkdir for the history that fails. [runner] It can leave part of the directories [known].
#  E9  A cp for the history that fails. [runner] It can leave part of the update [known].
#  E10 That a run with a filter does not update the history.
#  E22 That a run with a shard and no command file does not update the history.
#  E11 Anything about a run with RUN_TESTS_EXCLUDE set, even to an empty value, that the checks of the cases below do not show.
#      That includes normal and list mode runs, and runs that stop early. Examples of a normal run that goes on to start
#      commands with an exclusion that is not empty are: one that also has a filter, a command file, a shard or any mix of
#      them, one whose exclusion leaves out no command, one with a failed command, and one with an error that the runner
#      counts. Another example is a whole run with an empty exclusion.
#  E23 That a completed run with a filter, a command file, a shard or any mix of them, with or without RUN_TESTS_EXCLUDE, leaves
#      a history file that is already there unchanged. (The checks before these cases do not look at one.)
#  E24 A run with a RUN_TESTS_HISTORY file that is not empty.
#  E25 The update of the history in a completed whole run with a failed command.
#  E12 TMOUT in the details of failures.
#  E13 Tabs at the start of a command in those details. [runner] They are not printed.
#  E14 Tabs at the end of a command in those details. [runner] They are not printed.
#  E15 [runner] Reads and writes of the results that followed a link before the check for links [known].
#  E16 [runner] Links in the path to a saved file.
#  E17 [runner] Hard links.
#  E18 [runner] Changes, files or links after a check, or other races.
#  E19 INCOMPLETE marks after a signal. [runner] It can end the run first [known], so the saved files can be without them.
#  E20 A real error in the update in the history case with an error before the update, if a wrong runner went on to it there. No
#      step of it is made to fail.
#  E21 [runner] A hard link to results.tsv or failures.txt has its INCOMPLETE mark too [known], and a command can write that text
#      elsewhere.
# The fake tools. Where an item is a check or step of a fake tool, no case need fail with a correct runner if only that is removed:
#  F1  The check of a claim for the file "unexpected".
#  F2  The same check for a link with that name.
#  F3  The comparison of a claim's name with the planned names. (Without the names themselves, each call is refused.)
#  F4  The check that nothing has the mark's name.
#  F5  The check that no link has the mark's name.
#  F6  set -C. (Without the mark itself, the next check refuses the call.)
#  F7  The check after the claim that the mark is a regular file.
#  F8  The check after the claim that the mark is no link.
#  F9  The status of the subshell that makes the mark.
#  F10 F4 and F6 together: a repeated call could then use the mark again.
#  F11 That of two calls at once only one can make the mark. With set -C, that is [known], not shown for each bash and file system.
#  F12 A special file that appears at a mark's name after F4. With set -C, bash can still open it [known].
#  F13 A claim made before all later work. (Removing one is not a gap. Moving one is a gap only where a correct call still makes
#      the mark and its work does not need it.) The shard awk that runs the real awk reads the runner before its claim, only to
#      check its program argument, and never runs that text.
#  F14 A mark shows only that its call was claimed, not that the call's later work was done.
#  F15 A call that has looked for "unexpected" can still claim its mark after another call makes that file.
#  F16 The text of a long awk or shell program that a fake tool never runs.
#  F17 "unexpected" is there, but its line cannot be added. The case fails, and a call that then looks cannot claim.
#  F18 The line is added only in part. The case fails if the file is there.
#  F19 "unexpected" is a link to a file. The same holds as for F17 [known].
#  F20 "unexpected" is a link to nothing. While it is, a call that looks cannot claim, but the check after the run does not see
#      it [known]. If the line is written, the link's file is made [known], and the check sees that. If not, the case can pass
#      as in F21.
#  F21 The line cannot be written, and nothing has the name "unexpected". Unless F24, F25 or F26 applies, the call still ends with
#      99. If the runner does not use its status and nothing that is checked is missing, the case can pass.
#  F22 After F21, a later planned call can claim its mark.
#  F23 After F21, the line of a later refusal can fail to be written too.
#  F24 In the fake cut with errexit for records_message, a line that cannot be written can end it first, with another status
#      than 0 [known].
#  F25 The same in the fake cut of records_cut in list mode [known].
#  F26 A signal during a line for "unexpected" can give another status, or end the main shell [known]. This is not shown for
#      each platform.
#  F27 In the fake cmp, the path of its file argument.
#  F28 In the fake cmp, that this is a regular file.
#  F29 In the fake cmp, that it is no link.
#  F30 In the fake cmp, that the call before has its second mark.
#  F31 In the fake cmp, the form of its input.
#  F32 In the fake cmp, that its input is the same as the file.
#  F33 In the fake cmp, the number of arguments.
#  F34 In the fake cmp, -s.
#  F35 In the fake cmp, -.
#  F56 In the other fake tools, each check that only refuses a call, if no other item covers that check.
#  F36 The fake cmp compares only up to the first NUL byte [known].
#  F37 The fake cmp does not use the status of read. A read error after all of the planned text looks like its end [known].
#  F38 The second mark of the fake cmp comes after its comparisons only in the code.
#  F39 A wrong order of cmp calls. The place, path, form, second mark and repeated claim can each refuse some of these, but not
#      each one. The list and the last comparison have the same form.
#  F40 The check that a planned text is the same.
#  F41 The check that a planned text is not empty.
#  F42 The status of the print of a planned text.
#  F43 That print itself, for cat, cut, sort, the awk of the shard or order, or dirname. Their output marks would then no longer
#      show a print. (For make and the two times, a case would fail.)
#  F44 An output mark does not show that the next program or the runner read the text.
#  F45 bash may not report each output error [known].
#  F46 text_of reads only up to the first NUL byte [known].
#  F47 text_of does not find a read error after all of the planned text [known].
#  F48 In the two lines that the fake cat compares when it must fail, bash leaves out NUL bytes [known], so they are not seen.
#  F49 The fake cat does not compare later lines. (Without two whole lines, it prints nothing and ends with 98.)
#  F50 The fake cat does not check how its reading ends, so a late read error looks like the end [known]. It compares no text at all
#      unless it must print a valid text and then fail.
#  F51 After a signal, there is no mark only if neither the main shell nor the subshell that makes it goes on [known].
#  F52 The awk that prints 1.0 as the duration and fails has no output mark. (Its row must have exactly 1.0. In the runner's code,
#      only what $(...) gives for the output of this awk can give that. $(...) can change that output, for example by removing
#      newlines at its end.)
#  F53 A time of 0.0 in a row does not show the exact start or end time that was read. Other texts can give it too. That a
#      missing one would give 1.0 or -1.0 needs an awk that takes an empty time as 0 [known].
#  F54 That settings, aliases and functions of this shell do not reach a mark, and that a case's settings do not change one
#      [known].
#  F55 That the fake clock calls do not overlap. (The runner waits for each one, or for its process.)
# What the checks of these cases do not see. It is [known] that $(...) removes newlines at the end, that [[ ]] ignores its
# status, that -e, -f, -s, cat and cmp follow links, and that -e, -f and -s are false when nothing is found:
#  V1  A planned mark that is a link to a regular file.
#  V2  After a run that must end with 2: a part of a total that does not start like one.
#  V3  There: results.tsv or failures.txt that is missing, a link or not a regular file, for the incomplete mark. (Another check
#      of a case can find some of these.)
#  V4  There: whether a newline ends that mark, and whether tail failed after it printed the mark.
#  V5  records_no_pass: rows. It checks only that results.tsv is not a regular file or a link to one.
#  V6  records_no_pass: a PASS line whose time has six or more characters, which %6s does not pad [known].
#  V7  records_one_error: more than one failed step in the same command's process.
#  V8  records_none_started: a link to nothing at ran, 1.log or 2.log. (It also misses a missing stdout file, but each call comes
#      after a records_run with status 2, which finds that.)
#  V9  records_none_started: a command that started and left none of these. The other start checks have this limit too.
#  V10 records_rows: lines that are empty or exactly the incomplete mark. Because of what awk does, it also does not see that the
#      last newline is missing [known], or that results.tsv is a link [known]. (A missing column is like an empty one to it
#      [known], but each call expects text in the columns that it prints.)
#  V31 records_rows: columns other than 1 and the one that it prints, and more columns than the runner writes. In its calls, that
#      leaves out the command in all but the two history cases that exclude a command, the time in all but three cases, the CPU
#      seconds in all but the six CPU cases, and the
#      status in those six. (Only in the three cases where the fake cmp is called for results.tsv does it check each column, and
#      that there are no more, at that comparison. It checks only the form of the time and the CPU seconds. F36 and F37 are
#      limits of that check.)
#  V32 records_rows: different rows can give the same text, because it does not escape what it prints.
#  V11 Newlines at the end of the list mode output with errexit. Nor is the status of cat checked for any list mode output.
#  V12 Newlines at the end of failures.txt where its text is checked, whether it is a link there, and the status of cat.
#  V13 A link to nothing at failures.txt after the two passes with the same text.
#  V14 After the make that fails: a command that started and left stdout empty. The list's mode is not checked.
#  V15 The short shard awk: newlines at the end of awk-status, a link there, and the status of cat.
#  V16 The short shard awk: awk-output that is missing, a link to nothing, or a link to an empty file. If the shell cannot open
#      awk-output, the status need not be from the real awk [known].
#  V17 Old results: newlines at the end of their names and text, a link at 1.done, which cat follows [known], a link at the
#      results directory, which ls and cat follow [known], modes that no other check of this case finds, the status of ls and
#      cat, and a type of 1.done from which cat reads the same text.
#  V18 After the log that cannot be set up: a link to nothing at ran or failures.txt.
#  V19 records_tree_is_planned: newlines at the end of the output of ls.
#  V20 records_tree_is_planned: modes that it does not find, times and hard links.
#  V21 records_tree_is_planned: files elsewhere, such as temporary ones, whose names can vary.
#  V22 records_tree_is_planned: a change that was undone.
#  V23 noclobber: newlines at the end of the names in the results directory, modes and types of its files that no other check of
#      this case finds, and the status of ls there.
#  V24 noclobber: a 2.log that is a link to nothing.
#  V25 The first link to failures.txt: newlines at the end of its target, a link in place of the target, and the status of cat.
#  V26 The second one: a link to nothing in place of its target.
#  V27 Files whose names are not those of records: only two of the eight are looked for, and a link to a file counts as one.
#  V29 The history cases: whether a compared file is a link. (The last one checks this only for the history, before its run and
#      just before it compares it.)
#  V33 The last history case: times, hard links and modes of the history that no other check of this case finds.
#  V34 The history cases that exclude a command: links in the path to the history's directory, and to the history in the last one.
#  V35 The history cases that exclude a command: a change of the history that was undone.
#  V36 The history cases that exclude a command: more than one total, and what follows "in " in the total.
#  V30 Other failed command substitutions whose output still passes a check.
# Time, this test's own shell, and platforms:
#  T1  The limit of 120 seconds for a run counts the start of each fake tool, the subshell of each claim and the output marks.
#      None of these was measured. The limit can stop a run that is only slow, not only one that waits forever. Both fail the test.
#  T2  In the cases with pipes, each wait in mv ends when the fake sleep opens its pipe [known], so it includes sleep's claim.
#  T3  An output mark delays the end of its fake tool. The next program, a pipeline or a command substitution can see the end of
#      its output later [known]. That cost was not measured, and is not known to be harmless.
#  T4  That the readers of planned texts, which have no NUL byte, read to the end and close no pipe early. This needs tools that
#      work as they should, and is not shown for each system [known].
#  T5  failglob in this test's own shell.
#  T6  noglob in this test's own shell.
#  T7  noclobber in this test's own shell.
#  T8  A relative TMPDIR for this test's own shell.
#  T9  Other settings of this test's own shell.
#  T10 Relative entries in PATH.
#  T11 Where the copied runner and its tools make temporary files. They get a TMPDIR in this test's own directory, but which
#      directory each one uses is not checked.
#  T12 A temporary directory with a colon in its path is not supported. The check below fails before these cases make anything.
#  T13 One where no program can be run is not supported. The first run of the copied runner fails there [known]. Neither T12 nor
#      T13 is a pass, a skip or a tested platform.
#  T14 Other directories that are not supported.
#  T15 macOS.
#  T16 bash 3.2 and other bash versions.
#  T17 Other locales.
#  T18 Other versions of the tools.
#  T19 Other file systems, such as network ones.
#  T20 Root. (What a comment says about root is general knowledge.)
#  T21 Other callers of run-tests.sh.
#  T22 The time that the whole test takes.
#  T23 The checks before these cases use the real worktree and compiler cache, and the caller's temporary directory and settings.
#      They come first.
case $work in
    /*) records=$work/records ;;
    *) records=$PWD/$work/records ;;
esac
[[ $records != *:* ]] || fail "not supported: there is a colon in the path of the temporary directory: $records"
[[ -d ${records%/*} && ! -L ${records%/*} && -O ${records%/*} && ! -e $records && ! -L $records ]] ||
    fail "${records%/*} is not this test's own new directory"
mkdir -p "$records/tree/tools" "$records/tree/build" "$records/tmp" "$records/home"
cp tools/run-tests.sh tools/suite-wall-limit.sh "$records/tree/tools/"
: > "$records/tree/tools/test-fast-builds.txt"
: > "$records/tree/tools/test-network-allowed.txt"
printf 'made-up compiler\n' > "$records/tree/build/ablac"
# (Files that the pattern [12] matches in the directory where the copied runner works.)
: > "$records/tree/1"
: > "$records/tree/2"
records_tree=$(cd -- "$records/tree/tools/.." && pwd) || fail "cannot enter $records/tree"   # (as the runner writes it)
real_mv=$(type -P mv) || fail "mv is not on PATH"
real_awk=$(type -P awk) || fail "awk is not on PATH"
real_bash=$(type -P bash) || fail "bash is not on PATH"
records_count=0 records_starts=0

# records_new <list text, as printf's format>: a new case with that command list, and no fake tool.
records_new() {
    records_count=$((records_count + 1))
    records_dir=$records/case-$records_count
    records_fakes=()
    mkdir -p "$records_dir/bin"
    # shellcheck disable=SC2059
    printf -- "$1" > "$records_dir/commands"
}
# records_fake <tool> <text> [<mark>...]: that fake tool for this case, and the names of its planned marks ("call" when there are
# no names). It calls `reached` with the name of its mark, which can be left out for "call", and `unexpected` for a call that it
# does not allow. `output <text> <planned text> <status>` prints a planned text, claims the mark "output" and ends the fake tool.
# `text_of <file>` sets `text`. At the end of the file, read gives 1, which would end a fake tool with errexit, so its status is
# not used.
records_fake_start='#!/usr/bin/env bash
tool=${0##*/}
mark=$CASE_DIR/reached-$CASE_START-$tool
unexpected() { printf "%s\n" "$tool: $*" >> "$CASE_DIR/unexpected"; exit 99; }
reached() {
    local name=${1:-call}
    [[ ! -e $CASE_DIR/unexpected && ! -L $CASE_DIR/unexpected ]] || unexpected "$name, after an unexpected call"
    [[ $planned == *" $name "* ]] || unexpected "$name, which is not planned"
    [[ ! -e $mark-$name && ! -L $mark-$name ]] && (set -C && builtin true > "$mark-$name") 2> /dev/null &&
        [[ -f $mark-$name && ! -L $mark-$name ]] || unexpected "$name, again, or its mark could not be made"
}
text_of() {
    text=
    IFS= read -r -d "" text < "$1" || true
}
output() {
    [[ -n $2 && $1 == "$2" ]] || unexpected "its text is not the planned one"
    builtin printf "%s" "$1" || unexpected "its text could not be printed"
    reached output
    exit "$3"
}'
records_fake() {
    local tool=$1 text=$2 call planned=' ' start=$records_fake_start
    shift 2
    (($# > 0)) || set -- call
    for call in "$@"; do
        records_fakes+=("$tool-$call")
        planned+="$call "
    done
    # The Bash stand-in cannot use itself as the interpreter.
    if [[ $tool == bash ]]; then start="#!$real_bash"$'\n'${start#*$'\n'}; fi
    printf '%s\n' "$start" "planned=\"$planned\"" "$text" > "$records_dir/bin/$tool"
    chmod +x "$records_dir/bin/$tool"
}
# records_run <name> <status> [VAR=value...]: runs the case, with no other variable from this environment than PATH. Each run has
# its own output files and marks. With records_unprintable=1, the runner's stderr is a file that is open only for reading.
records_unprintable=
records_run() {
    local got=0 how=0 file run
    records_name=$1 records_want=$2
    shift 2
    records_starts=$((records_starts + 1))
    records_stdout=$records_dir/stdout-$records_starts
    records_stderr=$records_dir/stderr-$records_starts
    run=(env -i PATH="$records_dir/bin:$PATH" HOME="$records/home" TMPDIR="$records/tmp" JOBS=1 RUN_TESTS_MIN_FREE=0
        RUN_TESTS_OUTPUT="$records_dir/out" RUN_TESTS_COMMANDS="$records_dir/commands" RUN_TESTS_HISTORY="$records/none"
        CASE_DIR="$records_dir" CASE_TREE="$records_tree" CASE_START="$records_starts" REAL_MV="$real_mv" REAL_AWK="$real_awk" REAL_BASH="$real_bash" "$@"
        timeout 120 "$records_tree/tools/run-tests.sh" build/ablac)
    : > "$records_stderr"
    if [[ -n $records_unprintable ]]; then
        "${run[@]}" > "$records_stdout" 2< "$records_stderr" < /dev/null || got=$?
    else
        "${run[@]}" > "$records_stdout" 2>> "$records_stderr" < /dev/null || got=$?
    fi
    [[ ! -e $records_dir/unexpected ]] || fail "$records_name: a fake tool got a call that it does not expect" "$records_dir/unexpected"
    [[ $got == "$records_want" ]] || fail "$records_name: the runner exited $got, not $records_want" "$records_stderr"
    for file in ${records_fakes[@]+"${records_fakes[@]}"}; do
        [[ -f $records_dir/reached-$records_starts-$file ]] || fail "$records_name: the planned mark $file was not made" "$records_stderr"
    done
    if [[ $records_want == 2 ]]; then
        grep -E '^[0-9]+ passed, [0-9]+ failed in ' "$records_stdout" > /dev/null || how=$?
        ((how == 1)) || fail "$records_name: a run with an error printed a total, or grep failed (status $how)" "$records_stdout"
        for file in "$records_dir/out/results.tsv" "$records_dir/out/failures.txt"; do
            [[ ! -f $file || -L $file || $(tail -n 1 "$file") == 'INCOMPLETE: not a test result' ]] ||
                fail "$records_name: $file is not marked incomplete" "$file"
        done
    fi
}
records_says() { # stdout|stderr text
    grep -F -- "$2" "$records_dir/$1-$records_starts" > /dev/null || fail "$records_name: $1 does not say: $2" "$records_dir/$1-$records_starts"
}
records_never_says() { # stdout|stderr text
    local how=0
    grep -F -- "$2" "$records_dir/$1-$records_starts" > /dev/null || how=$?
    ((how == 1)) || fail "$records_name: $1 says this, or grep failed (status $how): $2" "$records_dir/$1-$records_starts"
}
# For a recorded pass that was refused.
records_no_pass() {
    [[ ! -f $records_dir/out/results.tsv ]] || fail "$records_name: the pass was saved" "$records_dir/out/results.tsv"
    records_never_says stdout 'PASS  '
}
# The runner counted exactly one record error.
records_one_error() { records_says stderr 'INCOMPLETE, not a test result: 1 record error(s) above'; }
# For one error in the list or its selection, before a command starts.
records_none_started() {
    records_says stderr 'the command list is not valid or complete (1 error(s) above), so nothing was run'
    [[ ! -s $records_stdout && ! -e $records_dir/out/ran && ! -e $records_dir/out/1.log && ! -e $records_dir/out/2.log ]] ||
        fail "$records_name: a command started, or its number was printed" "$records_stdout"
}
# records_rows: each other row below is a whole line of results.tsv that is not empty and is not exactly the incomplete mark,
# "INCOMPLETE: not a test result".
records_rows() { # <expected text> [<column>]: column 1 and that column (2 if none) of each other row, as "<column 1>:<that column> "...
    local rows
    rows=$(awk -F'\t' -v column="${2:-2}" '$0 != "" && $0 != "INCOMPLETE: not a test result" { printf "%s:%s ", $1, $column }' \
        "$records_dir/out/results.tsv") || fail "$records_name: no results.tsv"
    [[ $rows == "$1" ]] || fail "$records_name: the results are '$rows', not '$1'"
}

# Valid runs, and list mode with nothing selected.
records_new 'echo one\necho one\n'
records_run 'two passes with the same text' 0
records_rows '1:0 2:0 '
records_says stdout '2 passed, 0 failed in '
[[ ! -e $records_dir/out/failures.txt ]] || fail 'two passes: failures.txt is there'
records_new 'echo one\nexit 3\n'
records_run 'a pass and a failing status' 1
records_rows '1:0 2:3 '
records_says stdout '1 passed, 1 failed in '
records_says stdout "--- FAIL (exit 3) exit 3: $records_dir/out/2.log"
[[ $(cat "$records_dir/out/failures.txt") == $'2\t3\texit 3' ]] || fail 'a failing status: failures.txt differs' "$records_dir/out/failures.txt"
records_new 'echo one\n'
records_run 'list mode with nothing selected' 0 RUN_TESTS_LIST=1 RUN_TESTS_FILTER=no-such-command
[[ $(cat "$records_stdout"; echo .) == $'\n.' ]] || fail 'list mode with nothing selected: its output changed' "$records_stdout"
# List mode with errexit. The pattern none matches neither command.
records_new 'echo one\necho two\n'
records_run 'list mode with errexit' 0 SHELLOPTS=errexit RUN_TESTS_LIST=1 RUN_TESTS_FILTER=two RUN_TESTS_EXCLUDE=none
[[ $(cat "$records_stdout") == 2 ]] || fail 'list mode with errexit: its output is not 2' "$records_stdout"
records_run 'list mode with errexit and an exclusion' 0 SHELLOPTS=errexit RUN_TESTS_LIST=1 RUN_TESTS_EXCLUDE=two
[[ $(cat "$records_stdout") == 1 ]] || fail 'list mode with errexit and an exclusion: its output is not 1' "$records_stdout"
records_run 'list mode with errexit and a shard' 0 SHELLOPTS=errexit RUN_TESTS_LIST=1 RUN_TESTS_SHARD=2/2
[[ $(cat "$records_stdout") == 2 ]] || fail 'list mode with errexit and a shard: its output is not 2' "$records_stdout"

# The command list, selections with no command, and patterns that are not valid.
records_new 'echo one\n'
records_run 'a missing command list' 2 RUN_TESTS_COMMANDS="$records_dir/no-such-list"
records_says stderr 'cannot copy the command list'
records_new 'echo one\n'
records_fake cp '
# This copies nothing.
[[ $# == 2 && $1 == "$CASE_DIR/commands" && $2 == "$CASE_DIR/out/commands.txt" ]] || unexpected "$@"
reached'
records_run 'a list that cannot be opened' 2
records_says stderr 'cannot read the command list'
records_new 'echo one\necho two'
records_run 'a list with no newline at its end' 2
records_says stderr 'does not end with a newline, so its last command would be lost: echo two'
records_new 'echo one\necho t\000wo\necho three'
records_run 'a list with no newline at its end and a byte that cannot be read' 2
records_says stderr 'does not end with a newline'
records_says stderr 'could not be read exactly'
# cmp must find a difference here, because of the NUL byte, and not fail.
records_new 'echo one\necho t\000wo\n'
records_run 'a list with a byte that cannot be read' 2
records_says stderr "run-tests: the command list could not be read exactly: $records_dir/out/commands.txt"
records_never_says stderr 'cmp could not compare'
records_none_started
records_new ''
records_run 'an empty list' 2
records_says stderr 'no command was selected'
records_new '\n\n'
records_run 'a list of empty lines' 2
records_says stderr 'no command was selected'
records_new 'echo one\n'
records_run 'a filter that selects nothing' 2 RUN_TESTS_FILTER=no-such-command
records_says stderr 'no command was selected'
records_run 'an exclusion of everything' 2 RUN_TESTS_EXCLUDE=echo
records_says stderr 'no command was selected'
records_run 'a shard with no command' 2 RUN_TESTS_SHARD=2/2
records_says stderr 'no command was selected'
records_run 'two patterns that are not valid' 2 'RUN_TESTS_FILTER=[' 'RUN_TESTS_EXCLUDE=('
records_says stderr 'RUN_TESTS_FILTER is not a valid pattern: ['
records_says stderr 'RUN_TESTS_EXCLUDE is not a valid pattern: ('
# records_make [<mark>...]: a make that prints the case's list as the recipe and ends with MAKE_STATUS. The arguments are its
# planned marks.
records_make() {
    records_fake make '
[[ $# == 8 && $1 == -s && $2 == -n && $3 == -o && $4 == ablac && $5 == -o && $6 == build/ablac && $7 == test-serial &&
    $8 == COMPILER=build/ablac && -z ${MAKEFLAGS:-} && -z ${MFLAGS:-} ]] || unexpected "$@"
reached
if [[ $MAKE_STATUS == 0 ]]; then
    cat "$CASE_DIR/commands"
    exit 0
fi
text_of "$CASE_DIR/commands"
printf -v planned_text "echo one\n"
output "$text" "$planned_text" "$MAKE_STATUS"' "$@"
}
records_new 'echo one\n'
records_make call output
records_run 'a make that fails' 2 RUN_TESTS_COMMANDS= MAKE_STATUS=1
[[ -f $records_dir/out/commands.txt && ! -L $records_dir/out/commands.txt ]] || fail "$records_name: there is no plain list"
printf 'echo one\n' | cmp -s - "$records_dir/out/commands.txt" || fail "$records_name: the runner did not get the whole list"
records_says stderr "make cannot list the suite's commands"
[[ ! -s $records_stdout ]] || fail "$records_name: a command started" "$records_stdout"

# records_message <error> [VAR=value...]: one of eight errors before a command starts, with errexit, in list mode and not. Each
# mode is run with a message that can be printed, and then with one that cannot.
records_message() {
    local error=$1 mode list
    shift
    for mode in list normal; do
        list=
        [[ $mode == normal ]] || list=1
        records_run "$mode mode with errexit: $error" 2 SHELLOPTS=errexit RUN_TESTS_LIST="$list" "$@"
        records_says stderr "$error"
        records_unprintable=1
        records_run "$mode mode with errexit, and no message: $error" 2 SHELLOPTS=errexit RUN_TESTS_LIST="$list" "$@"
        records_unprintable=
        [[ ! -e $records_dir/out/1.log ]] || fail "$records_name: a command started"
    done
}
records_new 'echo one\n'
records_message 'JOBS must be a positive integer, got x' JOBS=x
records_message 'RUN_TESTS_SHARD must look like 1/2, got x' RUN_TESTS_SHARD=x
records_message 'RUN_TESTS_SHARD: shard 3 of 2' RUN_TESTS_SHARD=3/2
records_message 'cannot copy the command list' RUN_TESTS_COMMANDS="$records_dir/no-such-list"
records_message 'RUN_TESTS_FILTER is not a valid pattern: [' 'RUN_TESTS_FILTER=['
records_new 'echo one\necho two'
records_message 'does not end with a newline, so its last command would be lost: echo two'
records_new 'echo t\000wo\n'
records_message 'the command list could not be read exactly'
records_new 'echo one\n'
records_fake cut '
[[ $# == 1 && $1 == -f1 ]] || unexpected "$@"
reached
cat > /dev/null
exit 1'
records_message 'the numbers of the selected commands could not be read'

# Steps that select and order the commands. The fake tools are written to read their input before they print, so that the step
# before them need not fail. (In the awk that runs the real one, the shell reads one line. The real awk then reads the rest,
# which is general knowledge.)
for how in 'fails:could not be read or split into shards' 'loses:1 of 2 selected commands were left' \
    'newline:the selected commands do not end with a newline' 'nul:a step that selects or orders the commands printed a NUL byte'; do
    calls=(call)
    [[ $how != fails:* ]] || calls+=(output)
    records_new 'echo one\necho two\n'
    records_fake cat '
[[ $# == 0 ]] || unexpected "$@"
reached
IFS= read -r first && IFS= read -r second || exit 98
while IFS= read -r line; do :; done
case $CAT_HOW in
    fails)
        printf -v text "%s\n%s\n" "$first" "$second"
        printf -v planned_text "1\techo one\t0\n2\techo two\t0\n"
        output "$text" "$planned_text" 1
        ;;
    loses) printf "%s\n" "$first" ;;
    newline) printf "%s\n%s" "$first" "$second" ;;
    nul) printf "%s\n%s\000\n" "$first" "$second" ;;
esac' "${calls[@]}"
    records_run "a cat of the selected commands: ${how%%:*}" 2 CAT_HOW="${how%%:*}"
    records_says stderr "${how#*:}"
    records_none_started
done
# records_cut <-f1 or -f2> <text, as printf's format> <status> <error> [<list> <filter> <valid text>]: the cut of the numbers
# before (-f1) or after (-f2) the commands are ordered gives that text and status. For -f2, the cut -f1 before it gives the valid
# text.
records_cut() {
    local mode list_mode calls=(-f1)
    [[ $1 == -f1 ]] || calls+=(-f2)
    [[ $3 == 0 ]] || calls+=(output)
    records_new "${5:-$ran}"
    # shellcheck disable=SC2059
    printf -- "$2" > "$records_dir/numbers"
    # shellcheck disable=SC2059
    printf -- "${7:-$both}" > "$records_dir/valid"
    records_fake cut '
[[ $# == 1 && ($1 == -f1 || $1 == -f2) ]] || unexpected "$@"
reached "$1"
cat > /dev/null
if [[ $1 == "$CUT_CALL" && $CUT_STATUS != 0 ]]; then
    text_of "$CASE_DIR/numbers"
    printf -v planned_text "1\n2\n"
    output "$text" "$planned_text" "$CUT_STATUS"
elif [[ $1 == "$CUT_CALL" ]]; then
    cat "$CASE_DIR/numbers"
    exit 0
fi
cat "$CASE_DIR/valid"' "${calls[@]}"
    for mode in 'normal mode' 'list mode with errexit'; do
        list_mode=()
        [[ $mode == 'normal mode' ]] || list_mode=(RUN_TESTS_LIST=1 SHELLOPTS=errexit)
        records_run "a cut $1 that gives '$2' and ends with $3 ($mode)" 2 CUT_CALL="$1" CUT_STATUS="$3" RUN_TESTS_FILTER="${6:-}" \
            ${list_mode[@]+"${list_mode[@]}"}
        records_says stderr "$4"
        records_none_started
    done
}
ran='echo one > "$RUN_TESTS_OUTPUT/ran"\necho two > "$RUN_TESTS_OUTPUT/ran"\n'
both='1\n2\n'
unknown="a command number is unknown, repeated or not selected: "
ordering="ordering gave a command number that is unknown, repeated or not selected: "
records_cut -f1 '1\n2\n' 1 'the numbers of the selected commands could not be read'
records_cut -f2 '1\n2\n' 1 'the selected commands could not be ordered'
records_cut -f1 '1\n2' 0 'the numbers of the selected commands do not end with a newline'
records_cut -f2 '1\n2' 0 'the ordered command numbers do not end with a newline'
records_cut -f1 '1\n' 0 '1 of 2 selected commands were left'
records_cut -f2 '1\n' 0 'ordering left 1 of 2 selected commands'
# (This must be found before the order step. Its cut -f2 is not planned here.)
records_cut -f1 '2\n1\n' 0 'the numbers of the selected commands are not in the order of the list: 1 after 2'
# For both cuts. Without quotes, the shell could split "1 2" into two valid numbers, and expand "[12]" to the names of the files
# 1 and 2 in the copied tree. As a value, "01" would be the number of a command in the list of ten.
ten='echo one\n'
for n in 2 3 4 5 6 7 8 9 10; do ten+='echo two\n'; done
for call in "-f1:$unknown" "-f2:$ordering"; do
    cut_call=${call%%:*} cut_error=${call#*:}
    records_cut "$cut_call" '1\n2\000\n' 0 'a step that selects or orders the commands printed a NUL byte'
    records_cut "$cut_call" '1\n\n2\n' 0 "$cut_error''"
    records_cut "$cut_call" '1 2\n' 0 "$cut_error'1 2'"
    records_cut "$cut_call" '[12]\n' 0 "$cut_error'[12]'"
    records_cut "$cut_call" '1\n1\n' 0 "$cut_error'1'"
    records_cut "$cut_call" '1\n7\n' 0 "$cut_error'7'"
    records_cut "$cut_call" '1\n' 0 "$cut_error'1'" 'echo one\necho two\n' two '2\n'
    records_cut "$cut_call" '01\n' 0 "$cut_error'01'" "$ten" one '1\n'
done
# records_sort <what it does> <status> <text, as printf's format> <error>: the sort of the order, with that text and status.
records_sort() {
    local calls=(call)
    [[ $2 == 0 ]] || calls+=(output)
    records_new 'echo one\necho two\n'
    # shellcheck disable=SC2059
    printf -- "$3" > "$records_dir/ordered"
    records_fake sort '
[[ $# == 4 && $1 == -t && $2 == $(printf "\t") && $3 == -k1,1nr && $4 == -k2,2n ]] || unexpected "$@"
reached
cat > /dev/null
if [[ $SORT_STATUS != 0 ]]; then
    text_of "$CASE_DIR/ordered"
    printf -v planned_text "%s\t1\n%s\t2\n" -1 -1
    output "$text" "$planned_text" "$SORT_STATUS"
fi
cat "$CASE_DIR/ordered"' "${calls[@]}"
    records_run "an ordering that $1" 2 SORT_STATUS="$2"
    records_says stderr "$4"
    records_none_started
}
records_sort fails 1 '-1\t1\n-1\t2\n' 'could not be ordered'
records_sort 'loses a number' 0 '-1\t1\n' 'ordering left 1 of 2'
records_sort 'repeats a number' 0 '-1\t1\n-1\t1\n' "$ordering'1'"
records_sort 'makes up a number' 0 '-1\t1\n-1\t7\n' "$ordering'7'"
# records_awk <mark>...: an awk that never runs the real one. The shard step gets the case's file "shard" and CASE_STATUS. The
# ranks of the order get a fixed text, with CASE_STATUS only when CASE_AWK is order. The duration gets CASE_TIME and CASE_STATUS,
# and the run's time is 1. The arguments are its planned marks.
records_awk() {
    printf -- '-1\t1\n' > "$records_dir/ranked"
    records_fake awk '
if [[ $# == 12 && $1 == "-F\t" && $2 == -v && $3 == "expected=$CASE_EXPECTED" && $4 == -v && $5 == "history=$CASE_TREE/tools/test-times.tsv" &&
    $6 == -v && $7 == release= && $8 == -v && $9 == idx=1 && ${10} == -v && ${11} == count=2 && -n ${12} ]]; then
    reached shard
    cat > /dev/null
    if [[ $CASE_STATUS != 0 ]]; then
        text_of "$CASE_DIR/shard"
        printf -v planned_text "1\techo one\nend\t1\n"
        output "$text" "$planned_text" "$CASE_STATUS"
    fi
    cat "$CASE_DIR/shard"
    exit 0
elif [[ $# == 6 && $1 == "-F\t" && $2 == -v && $3 == "history=$CASE_TREE/tools/test-times.tsv" && $4 == -v &&
    $5 == compiler=build/ablac && -n $6 ]]; then
    reached order
    cat > /dev/null
    if [[ $CASE_AWK == order ]]; then
        text_of "$CASE_DIR/ranked"
        printf -v planned_text "%s\t1\n" -1
        output "$text" "$planned_text" "$CASE_STATUS"
    fi
    cat "$CASE_DIR/ranked"
elif [[ $# == 5 && $1 == -v && $2 =~ ^b=[0-9]+[.][0-9]$ && $3 == -v && $4 =~ ^e=[0-9]+[.][0-9]$ &&
    $5 == "BEGIN { printf \"%.1f\", e - b }" ]]; then
    reached time
    printf "%s" "$CASE_TIME"
    exit "$CASE_STATUS"
elif [[ $# == 5 && $1 == -v && $2 =~ ^b=[0-9]+[.][0-9]$ && $3 == -v && $4 =~ ^e=[0-9]+[.][0-9]$ &&
    $5 == "BEGIN { printf \"%d\", e - b }" ]]; then
    reached elapsed
    printf 1
elif [[ $# == 2 && $1 == *"NR == 2 {"* && $2 == "$CASE_DIR/out/1.cpu" ]]; then
    reached cpu
    exec "$REAL_AWK" "$@"
else
    unexpected "$@"
fi' "$@"
}
records_new 'echo one\n'
records_awk order output
records_run 'an awk of the order that fails' 2 CASE_AWK=order CASE_STATUS=1
records_says stderr 'could not be ordered'
records_none_started
# records_shard <status> <commands> <text, as printf's format> <error> [<filter>]: a shard step with that status and text, which
# must be told to expect <commands> lines.
records_shard() {
    local calls=(shard)
    [[ $1 == 0 ]] || calls+=(output)
    records_new 'echo one\necho two\n'
    # shellcheck disable=SC2059
    printf -- "$3" > "$records_dir/shard"
    records_awk "${calls[@]}"
    records_run "a shard step that ends with $1 and gives '$3'" 2 RUN_TESTS_SHARD=1/2 RUN_TESTS_FILTER="${5:-}" \
        CASE_AWK=shard CASE_STATUS="$1" CASE_EXPECTED="$2"
    records_says stderr "$4"
    records_none_started
}
records_shard 1 2 '1\techo one\nend\t1\n' 'could not be read or split into shards'
records_shard 0 2 '1\techo one\n' 'not complete'
records_shard 0 2 '1\techo one\nend\t2\n' '1 of 2 selected commands were left'
records_shard 0 2 'end\t1\n' 'were lost'
records_shard 0 2 '9\techo one\nend\t1\n' "run-tests: $unknown'9'"
records_shard 0 2 '1\techo one\n1\techo one\nend\t2\n' "run-tests: $unknown'1'"
records_shard 0 1 '1\techo one\nend\t1\n' "run-tests: $unknown'1'" two
# A real shard step that gets one line too few: the fake awk reads one line, and then runs the real one.
records_new 'echo one\necho two\n'
records_fake awk '
runner=$(<"$CASE_TREE/tools/run-tests.sh")
quote=\'"'"'
before="-v count=\"\$shard_count\" $quote"
after="$quote | cut -f1,2"
[[ $runner == *"$before"*"$after"* ]] || unexpected "no shard program in the runner"
program=${runner#*"$before"}
program=${program%%"$after"*}
[[ $# == 12 && $1 == "-F\t" && $2 == -v && $3 == expected=2 && $4 == -v && $5 == "history=$CASE_TREE/tools/test-times.tsv" &&
    $6 == -v && $7 == release= && $8 == -v && $9 == idx=1 && ${10} == -v && ${11} == count=2 && ${12} == "$program" ]] || unexpected "$@"
reached
IFS= read -r line
status=0
"$REAL_AWK" "$@" > "$CASE_DIR/awk-output" || status=$?
echo "$status" > "$CASE_DIR/awk-status"
cat "$CASE_DIR/awk-output"
exit "$status"'
records_run 'a shard step that gets one line too few' 2 RUN_TESTS_SHARD=1/2
records_says stderr 'could not be read or split into shards'
records_none_started
[[ $(cat "$records_dir/awk-status") == 1 && ! -s $records_dir/awk-output ]] || fail 'a shard step that gets one line too few: awk did not refuse it'
records_new 'echo one\necho two\n'
records_run 'the first of two shards' 0 RUN_TESTS_SHARD=1/2
records_rows '1:0 '
records_run 'the second of two shards' 0 RUN_TESTS_SHARD=2/2
records_rows '2:0 '

# cmp fails at its first comparison, or at one of the last three. The fake cmp makes its second mark after it has checked its
# input, and each call but the first needs both marks of the one before it.
for compare in 'list:could not be read exactly' 'results.tsv:does not hold exactly the results of this run' \
    'failures.txt:does not hold exactly the failures of this run' 'final:the command list changed during the run'; do
    calls=(list list-input)
    [[ $compare == list:* ]] || calls+=(results.tsv results.tsv-input failures.txt failures.txt-input final final-input)
    records_new 'exit 3\n'
    records_fake cmp '
before=
for call in list results.tsv failures.txt final; do
    [[ -z $before || -f $mark-$before-input ]] || unexpected "$@"
    [[ -f $mark-$call ]] || break
    before=$call
done
case $call in
    list | final) file=commands.txt ;;
    *) file=$call ;;
esac
[[ $# == 3 && $1 == -s && $2 == - && $3 == "$CASE_DIR/out/$file" && -f $3 && ! -L $3 ]] || unexpected "$@"
reached "$call"
IFS= read -r -d "" input
IFS= read -r -d "" saved < "$3"
# (Only the numbers of the time and the CPU seconds in the row of results.tsv are not known before.)
case $call in
    list | final) printf -v form "^exit 3\n$" ;;
    results.tsv) printf -v form "^1\t3\t-?[0-9]+[.,][0-9]\texit 3\t[0-9]+([.,][0-9])?\n$" ;;
    failures.txt) printf -v form "^1\t3\texit 3\n$" ;;
esac
[[ $input =~ $form && $input == "$saved" ]] || unexpected "$@"
reached "$call-input"
[[ $call != "$CMP_FAILS" ]] || exit 2
exit 0' "${calls[@]}"
    records_run "a cmp that fails for ${compare%%:*}" 2 CMP_FAILS="${compare%%:*}"
    grep -F 'cmp could not compare (status 2), so this could not be ruled out: ' "$records_stderr" | grep -F -- "${compare#*:}" > /dev/null ||
        fail "$records_name: stderr does not say which comparison failed" "$records_stderr"
    if [[ ${compare%%:*} != list ]]; then
        records_one_error
        records_rows '1:3 '
    fi
done
# The results directory: ls or mkdir fails, or old results are not removed.
records_new 'echo one\n'
records_fake ls '
[[ $# == 2 && $1 == -A && $2 == "$CASE_DIR/out" ]] || unexpected "$@"
reached
exit 1'
records_run 'an ls that fails' 2
records_says stderr 'ls cannot list the results directory'
records_new 'echo one\n'
records_fake mkdir '
[[ $# == 2 && $1 == -p && $2 == "$CASE_DIR/out" ]] || unexpected "$@"
reached
exit 1'
records_run 'a results directory that cannot be made' 2
records_says stderr 'cannot make the results directory'
for status in 1 0; do
    records_new 'exit 3\n'
    mkdir "$records_dir/out"
    printf '0 1.0 0.0\n' > "$records_dir/out/1.done"
    records_fake rm '
# This removes nothing.
[[ $# == 2 && $1 == -rf && $2 == "$CASE_DIR/out" ]] || unexpected "$@"
reached
exit "$REMOVE_STATUS"'
    records_run "old results that are not removed, with status $status" 2 REMOVE_STATUS="$status"
    if [[ $status == 1 ]]; then records_says stderr 'cannot remove the old results'; else records_says stderr 'is not empty after it was made'; fi
    [[ $(ls -A "$records_dir/out") == 1.done && $(cat "$records_dir/out/1.done") == '0 1.0 0.0' ]] || fail "$records_name: the old results changed"
done

# Records. Both commands end with 0, but this mv then writes the case's text over the record of command CASE_CHANGES. The runner
# calls wait for the process that runs mv before it reads the record.
records_mv() {
    records_fake mv '
[[ $# == 3 && $1 == -f && $2 == "$3.next" && ($3 == "$CASE_DIR/out/1.done" || $3 == "$CASE_DIR/out/2.done") &&
    -f $2 && ! -L $2 && ! -e $3 && ! -L $3 ]] || unexpected "$@"
reached "${3##*/}"
"$REAL_MV" -f "$2" "$3" || exit 98
[[ $3 == "$CASE_DIR/out/$CASE_CHANGES.done" ]] || exit 0
cat "$CASE_DIR/record" > "$3"' 1.done 2.done
}
for record in '' '\n' '0' '0 1.0\n' '0 1.0 0.0' '0 1.0 0.0 x\n' '0 1.0 0.0\n\n' '0 1.0 0.0\n0 1.0 0.0\n' '0 1.0 0.0\nx' \
    '256 1.0 0.0\n' '999 1.0 0.0\n' '-1 1.0 0.0\n' '00 1.0 0.0\n' 'x 1.0 0.0\n' ' 1.0 0.0\n' '0  0.0\n' '0 x 0.0\n' '0 1.0 \n' '0 1.0 x\n' '0 1.0 -0.1\n' \
    '0 1 0.0\n' '0 1.00 0.0\n' '0 01.0 0.0\n' '0 1,000.0 0.0\n' '0 1.0e1 0.0\n' '0 +1.0 0.0\n' '0 1.0 1\n' '0 1.0 0,0,0\n'; do
    records_new 'echo one\necho two\n'
    # shellcheck disable=SC2059
    printf -- "$record" > "$records_dir/record"
    records_mv
    records_run "a record of '$record'" 2 CASE_CHANGES=2
    records_says stderr 'command 2 has no valid record'
    records_says stderr 'command 2 has no saved result'
    records_rows '1:0 '
done
for record in '0 -0.1 0.0\n' '0 12.3 0\n' '0 0,1 10,0\n'; do
    records_new 'echo one\necho two\n'
    # shellcheck disable=SC2059
    printf -- "$record" > "$records_dir/record"
    records_mv
    records_run "a valid record of '$record'" 0 CASE_CHANGES=2
    records_rows '1:0 2:0 '
done
records_new 'echo one\necho two\n'
printf '255 1.0 0.0\n' > "$records_dir/record"
records_mv
records_run 'a valid record with status 255' 1 CASE_CHANGES=2
records_rows '1:0 2:255 '
# A PASS line after an error that the runner counted for the other command.
records_new 'echo one\necho two\n'
printf 'x\n' > "$records_dir/record"
records_mv
records_run 'a pass after an error' 2 CASE_CHANGES=1
records_says stdout 'INCOMPLETE PASS '
records_says stdout 'INCOMPLETE: no PASS or FAIL line above or below is part of a complete test result'
records_rows '2:0 '

# The process around a command leaves a valid record and ends with 1: its mv fails after it moved the record.
for status in 0 3; do
    records_new "exit $status\\n"
    records_fake mv '
[[ $# == 3 && $1 == -f && $2 == "$3.next" && $3 == "$CASE_DIR/out/1.done" && -f $2 && ! -L $2 && ! -e $3 && ! -L $3 ]] || unexpected "$@"
reached
"$REAL_MV" -f "$2" "$3" || exit 98
exit 1'
    records_run "a process that ends with 1 after it records status $status" 2
    records_says stderr "command 1 exited $status; its record is incomplete"
    records_says stderr "command 1 recorded status $status, but its process ended with 1"
    if [[ $status == 0 ]]; then
        records_no_pass
    else
        records_one_error
        records_rows '1:3 '
        records_says stdout "--- FAIL (exit 3) exit 3: $records_dir/out/1.log"
        records_says stdout 'INCOMPLETE FAIL '
    fi
done

# Steps around a command that fail. (With 1:1.0, the record is valid, so the command's process can find the error only from the
# status of the step.)
for time in 1: 0: 1:1.0; do
    records_new 'exit 3\n'
    records_awk order cpu time elapsed
    records_run "a failing command, and a time step that prints '${time#*:}' and ends with ${time%%:*}" 2 \
        CASE_AWK=time CASE_STATUS="${time%%:*}" CASE_TIME="${time#*:}"
    records_says stderr 'command 1 exited 3; its record is incomplete'
    records_says stderr 'command 1: cannot work out its time'
    if [[ -z ${time#*:} ]]; then
        records_says stderr 'command 1 has no valid record'
    else
        records_one_error
        records_rows '1:3 '
        records_rows '1:1.0 ' 3
    fi
done
# (The directory in place of the record file makes its write fail. This mv does not move it: it writes a part of a record.)
records_new 'mkdir "$RUN_TESTS_OUTPUT/1.done.next"; exit 3\n'
records_fake mv '
[[ $# == 3 && $1 == -f && $2 == "$CASE_DIR/out/1.done.next" && $3 == "$CASE_DIR/out/1.done" && -d $2 && ! -e $3 && ! -L $3 ]] || unexpected "$@"
reached
printf 3 > "$3"'
records_run 'a failing command, and a record that cannot be written' 2
records_says stderr 'command 1 exited 3; its record is incomplete'
records_says stderr 'command 1: cannot write its record'
records_says stderr 'command 1 has no valid record'
records_new 'exit 3\n'
records_fake mv '
[[ $# == 3 && $1 == -f && $2 == "$CASE_DIR/out/1.done.next" && $3 == "$CASE_DIR/out/1.done" && -f $2 && ! -L $2 && ! -e $3 && ! -L $3 ]] || unexpected "$@"
reached
echo x > "$3"
exit 1'
records_run 'a failing command, and a record that cannot be moved' 2
records_says stderr 'command 1 exited 3; its record is incomplete'
records_says stderr 'command 1: cannot move its record into place'
records_says stderr 'command 1 has no valid record'
records_new 'mkdir "$RUN_TESTS_OUTPUT/2.network"\nexit 3\n'
records_run 'a failing command, and a network log that cannot be made or removed' 2
records_says stderr 'command 2: cannot make or empty its network log'
records_says stderr 'command 2 exited 3; its record is incomplete'
records_says stderr 'command 2: cannot remove its network log'
records_never_says stderr 'refused network call'
records_one_error
records_rows '1:0 2:3 '
# Command 1 puts a directory in place of the log of command 2, for root too (general knowledge). With JOBS=1, command 1 has ended
# before command 2 can start. Command 2 would make "ran".
records_new 'mkdir "$RUN_TESTS_OUTPUT/2.log"\necho ran > "$RUN_TESTS_OUTPUT/ran"\n'
records_run 'a log that cannot be set up' 2
records_says stderr 'run-tests: INCOMPLETE: command 2: not started, because its log or input could not be set up'
records_says stderr "run-tests: INCOMPLETE: command 2 has no valid record (its process ended with 1, log $records_dir/out/2.log): echo ran > "
records_says stderr 'INCOMPLETE, not a test result: 3 record error(s) above, 0 failure(s) with a valid record'
records_says stderr 'run-tests: INCOMPLETE: command 2 has no saved result: '
records_says stderr '2 commands were selected, but there are 1 results, 1 passes and 0 failures'
records_never_says stderr 'command 1'
records_never_says stderr ' exited '
records_never_says stderr 'refused network call'
records_never_says stdout '(exit '
records_says stdout 'cpu  mkdir '   # (only a PASS line has this)
records_rows '1:0 '
[[ ! -e $records_dir/out/ran && ! -e $records_dir/out/failures.txt ]] || fail "$records_name: command 2 started, or has a failure"
[[ -d $records_dir/out/2.log && ! -L $records_dir/out/2.log ]] || fail "$records_name: the directory is not there"
[[ ! -e $records_dir/out/2.network && ! -L $records_dir/out/2.network ]] || fail "$records_name: the network log of command 2 is still there"
# records_tree_is_planned: for the copied tree after an earlier run, which made its cache stamp.
records_tree_is_planned() {
    local name
    for name in "$records_tree" "$records_tree/build" "$records_tree/tools"; do
        [[ -d $name && ! -L $name ]] || fail "$records_name: $name is not a directory"
    done
    for name in 1 2 build/ablac build/.abla-cache.compiler tools/run-tests.sh tools/suite-wall-limit.sh \
        tools/test-fast-builds.txt tools/test-network-allowed.txt; do
        [[ -f $records_tree/$name && ! -L $records_tree/$name ]] || fail "$records_name: $name is not a plain file"
    done
    name=$(LC_ALL=C ls -A "$records_tree") && [[ $name == $'1\n2\nbuild\ntools' ]] &&
        name=$(LC_ALL=C ls -A "$records_tree/build") && [[ $name == $'.abla-cache.compiler\nablac' ]] &&
        name=$(LC_ALL=C ls -A "$records_tree/tools") &&
        [[ $name == $'run-tests.sh\nsuite-wall-limit.sh\ntest-fast-builds.txt\ntest-network-allowed.txt' ]] ||
        fail "$records_name: the copied tree has other names: $name"
    for name in 1 2 tools/test-fast-builds.txt tools/test-network-allowed.txt; do
        [[ ! -s $records_tree/$name ]] || fail "$records_name: $name is not empty"
    done
    printf 'made-up compiler\n' | cmp -s - "$records_tree/build/ablac" || fail "$records_name: build/ablac changed"
    cksum < "$records_tree/build/ablac" | cmp -s - "$records_tree/build/.abla-cache.compiler" || fail "$records_name: the stamp changed"
    for name in run-tests.sh suite-wall-limit.sh; do
        cmp -s "$root/tools/$name" "$records_tree/tools/$name" || fail "$records_name: tools/$name is not the copied file"
    done
}
# With noclobber, the copied runner cannot empty the file that command 1 made, for root too (general knowledge).
records_new 'echo old text > "$RUN_TESTS_OUTPUT/2.network"\nexit 3\n'
records_name='before the run with noclobber in the runner'
records_tree_is_planned
records_run 'with noclobber in the runner, a failing command, and old text in a network log that cannot be emptied' 2 SHELLOPTS=noclobber
records_tree_is_planned
[[ $(LC_ALL=C ls -A "$records_dir/out") == $'1.log\n2.log\ncommands.txt\nfailures.txt\nresults.tsv' ]] ||
    fail "$records_name: the results directory has other names"
records_says stderr 'command 2: cannot make or empty its network log'
records_says stderr 'command 2 exited 3; its record is incomplete'
records_never_says stderr 'refused network call'
records_never_says stdout '(exit 97'
records_one_error
records_rows '1:0 2:3 '
[[ ! -s $records_dir/out/2.log ]] || fail "$records_name: the old text was added to the log" "$records_dir/out/2.log"
# (The next two commands write a made-up refusal themselves. They make no network call.)
records_new 'echo made up > "$ABLA_NET_GUARD_LOG"\n'
records_run 'a refused network call in a command that ends with 0' 1
records_rows '1:97 '
records_says stdout '(exit 97, log '
# (This one also puts a directory in place of its own log.)
records_new 'echo made up > "$ABLA_NET_GUARD_LOG"; mv "$RUN_TESTS_OUTPUT/1.log" "$RUN_TESTS_OUTPUT/1.moved"; mkdir "$RUN_TESTS_OUTPUT/1.log"; exit 3\n'
records_run 'a refused network call that cannot be added to the log' 2
records_says stderr 'command 1 exited 3, and its refused network call makes its status 97; its record is incomplete'
records_says stderr 'command 1: cannot add its refused network calls to its log'
records_one_error
records_rows '1:97 '

# records_timing [<mark>...]: a wall clock and a timing shell that reports status 3 without running the recipe.
# Clock call BAD_TIME emits BAD_TEXT and exits BAD_STATUS (1: run start, 2 and 3: command start and end, 4: run end).
# Other calls report 1.0. The fixture file "cpu", if present, supplies the command's CPU record.
records_timing() {
    records_fake node '
[[ $# == 2 && $1 == -p && $2 == "(Date.now() / 1000).toFixed(1)" ]] || unexpected "$@"
for count in 1 2 3 4; do
    [[ -e $mark-time-$count || -L $mark-time-$count ]] || break
done
reached "time-$count"
if ((count == BAD_TIME)); then
    [[ -z $BAD_TEXT ]] || output "$BAD_TEXT" 1.0 "$BAD_STATUS"
    exit "$BAD_STATUS"
fi
echo 1.0' time-1 time-2 time-3 time-4 "$@"
    records_fake bash '
if [[ ${1:-} != -c || ${2:-} != *"{ times; }"* ]]; then exec "$REAL_BASH" "$@"; fi
[[ $# == 6 && $3 == _ && $4 == "exit 3" && $5 == "$CASE_DIR/out/1.cpu" && -n $6 ]] || unexpected "$@"
reached command
[[ ! -e $CASE_DIR/cpu ]] || cat "$CASE_DIR/cpu" > "$5"
exit 3' command
}
# records_time <call> <status> <text> <error>
records_time() {
    records_new 'exit 3\n'
    if [[ -n $3 ]]; then records_timing output; else records_timing; fi
    records_run "time number $1, with status $2 and the text '$3'" 2 BAD_TIME="$1" BAD_STATUS="$2" BAD_TEXT="$3"
    records_says stderr "$4"
    if [[ $1 == 2 || $1 == 3 ]]; then records_says stderr 'command 1 exited 3; its record is incomplete'; fi
    records_one_error
    records_rows '1:3 '
    [[ -z $3 ]] || records_rows '1:0.0 ' 3
}
records_time 1 1 '' 'cannot read the time the run started'
records_time 4 1 '' 'cannot read the time the run ended'
for call in '2:command 1: cannot read its start time' '3:command 1: cannot read its end time'; do
    records_time "${call%%:*}" 1 '' "${call#*:}"
    records_time "${call%%:*}" 0 '' "${call#*:}"
    records_time "${call%%:*}" 1 1.0 "${call#*:}"
done
for cpu in ':0' 'x\n:0' '1\n:0' '-1.0\n:0' '1.5\n:1.5' '10,5\n:10,5'; do
    records_new 'exit 3\n'
    # shellcheck disable=SC2059
    [[ $cpu == :* ]] || printf -- "${cpu%:*}" > "$records_dir/cpu"
    records_timing
    records_run "CPU seconds of '${cpu%:*}'" 1 BAD_TIME=0
    records_says stdout '0 passed, 1 failed in '
    records_rows "1:${cpu##*:} " 5
done

# Two commands whose records the runner finds in a known order. Each process waits in mv until the fake sleep opens its pipe
# (general knowledge). sleep reads a line from both, and then puts the records in place as its case says.
records_pipes() {
    mkfifo "$records_dir/pipe-1" "$records_dir/pipe-2"
    records_fake mv '
[[ $# == 3 && $1 == -f && $2 == "$3.next" && -f $2 && ! -L $2 && ! -e $3 && ! -L $3 ]] || unexpected "$@"
case $3 in
    "$CASE_DIR/out/1.done") reached 1.done; echo ready > "$CASE_DIR/pipe-1" ;;
    "$CASE_DIR/out/2.done") reached 2.done; echo ready > "$CASE_DIR/pipe-2" ;;
    *) unexpected "$@" ;;
esac' 1.done 2.done
}
# Both in one look: a pass or a failure, and then a record that cannot be opened (or, for root, that is empty). That one must not
# get the status of the first.
for list in 'echo one\nexit 3\n:1:0 ' 'exit 4\necho two\n:1:4 '; do
    records_new "${list%%:*}"
    records_pipes
    records_fake sleep '
[[ $# == 1 && $1 == 0.2 ]] || unexpected "$@"
reached
read -r _ < "$CASE_DIR/pipe-1" && read -r _ < "$CASE_DIR/pipe-2" || exit 98
"$REAL_MV" -f "$CASE_DIR/out/2.done.next" "$CASE_DIR/out/2.done" && : > "$CASE_DIR/out/2.done" && chmod 000 "$CASE_DIR/out/2.done" || exit 97
"$REAL_MV" -f "$CASE_DIR/out/1.done.next" "$CASE_DIR/out/1.done"'
    records_run "a record that cannot be opened, after the result ${list#*:}" 2 JOBS=2
    records_says stderr 'command 2 has no valid record'
    records_rows "${list#*:}"
    records_never_says stdout ' echo two (exit '
    records_never_says stdout ' exit 3 (exit '
done
# The runner finds the record of command 2 first. results.tsv has the order of the list, and failures.txt that of the records.
records_new 'exit 4\nexit 3\n'
records_pipes
records_fake sleep '
[[ $# == 1 && $1 == 0.2 ]] || unexpected "$@"
if [[ ! -e $mark-2.done && ! -L $mark-2.done ]]; then
    reached 2.done
    read -r _ < "$CASE_DIR/pipe-1" && read -r _ < "$CASE_DIR/pipe-2" || exit 98
    "$REAL_MV" -f "$CASE_DIR/out/2.done.next" "$CASE_DIR/out/2.done"
elif [[ -e $CASE_DIR/out/1.done.next ]]; then
    reached 1.done
    "$REAL_MV" -f "$CASE_DIR/out/1.done.next" "$CASE_DIR/out/1.done"
else
    unexpected "$@"
fi' 2.done 1.done
records_run 'records found in another order' 1 JOBS=2
records_rows '1:4 2:3 '
[[ $(cat "$records_dir/out/failures.txt") == $'2\t3\texit 3\n1\t4\texit 4' ]] || fail 'another order: failures.txt differs' "$records_dir/out/failures.txt"

# The saved results, and files or text that should not be there.
records_new 'mkdir "$RUN_TESTS_OUTPUT/results.tsv"; exit 3\n'
records_run 'a result that cannot be saved' 2
records_says stderr 'cannot save the result of command 1 (status 3)'
records_says stderr 'out/results.tsv as incomplete'
records_says stdout '--- FAIL (exit 3) mkdir '
records_new 'mkdir "$RUN_TESTS_OUTPUT/results.tsv"\n'
records_run 'a pass that cannot be saved' 2
records_says stderr 'cannot save the result of command 1 (status 0)'
records_no_pass
records_new 'mkdir "$RUN_TESTS_OUTPUT/failures.txt"; exit 3\n'
records_run 'a failure that cannot be saved' 2
records_says stderr 'cannot save the failure of command 1 (status 3)'
records_says stderr 'out/failures.txt as incomplete'
records_says stdout '--- FAIL (exit 3) mkdir '
records_rows '1:3 '
for status in 1 0; do
    records_new 'echo one\nexit 3\n'
    records_fake sort '
# The order is fixed text. The sort of the results fails, or leaves one row that is cut off and has no newline.
if [[ $# == 4 && $1 == -t && $2 == $(printf "\t") && $3 == -k1,1nr && $4 == -k2,2n ]]; then
    reached order
    cat > /dev/null
    printf -- "-1\t1\n-1\t2\n"
    exit 0
fi
[[ $# == 4 && $1 == -n && $2 == -o && $3 == "$CASE_DIR/out/results.tsv" && $4 == "$3" ]] || unexpected "$@"
reached final
[[ $SORT_STATUS == 0 ]] || exit "$SORT_STATUS"
printf "1\t0\t1.0" > "$3"' order final
    records_run "a final sort that ends with $status and is wrong" 2 SORT_STATUS="$status"
    if [[ $status == 1 ]]; then records_says stderr 'cannot sort '; else records_says stderr 'does not hold exactly the results of this run'; fi
    records_one_error
    records_says stdout "--- FAIL (exit 3) exit 3: $records_dir/out/2.log"
done
for status in 3 0; do
    records_new "exit $status\\n"
    records_fake rm '
# This removes nothing. Only the removal of the record fails.
[[ $# == 2 ]] || unexpected "$@"
case $1:$2 in
    "-rf:$CASE_DIR/out") reached out ;;
    "-f:$CASE_DIR/out/1.network") reached 1.network ;;
    "-f:$CASE_DIR/out/1.cpu") reached 1.cpu ;;
    "-f:$CASE_DIR/out/1.done") reached 1.done; exit 1 ;;
    *) unexpected "$@" ;;
esac' out 1.network 1.cpu 1.done
    records_run "a record with status $status that cannot be removed" 2
    records_says stderr "cannot remove the record of command 1 (status $status)"
    if [[ $status == 3 ]]; then
        records_says stdout "--- FAIL (exit 3) exit 3: $records_dir/out/1.log"
        records_rows '1:3 '
    else
        records_no_pass
    fi
done
records_new 'echo one\necho "9\t0\t1.0\tmade up\t0.0" >> "$RUN_TESTS_OUTPUT/results.tsv"\n'
records_run 'an extra result' 2
records_says stderr 'does not hold exactly the results of this run'
records_never_says stderr 'cmp could not compare'
records_one_error
records_new 'echo made up > "$RUN_TESTS_OUTPUT/failures.txt"\n'
records_run 'a list of failures with no failure' 2
records_says stderr 'is there, but no command failed'
records_one_error
records_new 'echo "echo two" >> "$RUN_TESTS_OUTPUT/commands.txt"\n'
records_run 'a command list that changes during the run' 2
records_says stderr 'the command list changed during the run'
records_never_says stderr 'cmp could not compare'
records_one_error
# Links that each command makes in its own results directory. The last two lead to nothing.
records_new 'echo made up > "$RUN_TESTS_OUTPUT/target"; ln -s target "$RUN_TESTS_OUTPUT/failures.txt"\n'
records_run 'a link in place of the failures' 2
records_says stderr 'is there, but no command failed'
records_says stderr 'out/failures.txt as incomplete'
[[ -L $records_dir/out/failures.txt && $(cat "$records_dir/out/target") == 'made up' ]] || fail "$records_name: it was followed or changed"
records_new 'ln -s missing "$RUN_TESTS_OUTPUT/failures.txt"\n'
records_run 'a link to nothing in place of the failures' 2
records_says stderr 'is there, but no command failed'
records_says stderr 'out/failures.txt as incomplete'
[[ -L $records_dir/out/failures.txt && ! -e $records_dir/out/missing ]] || fail "$records_name: it was followed or changed"
records_new 'ln -s missing "$RUN_TESTS_OUTPUT/9.done"\n'
records_run 'a link to nothing in place of a record' 2
records_says stderr "a record is left over: $records_dir/out/9.done"
records_one_error
# Links to the right text when a saved file is compared at the end. (For the results, the fake sort leaves the one row as it is,
# because a real one may replace the link. That it may is general knowledge.)
records_new 'mv "$RUN_TESTS_OUTPUT/commands.txt" "$RUN_TESTS_OUTPUT/target"; ln -s target "$RUN_TESTS_OUTPUT/commands.txt"\n'
records_run 'a link to the same command list' 2
records_says stderr 'out/commands.txt is a link, so it was not compared'
records_one_error
records_new ': > "$RUN_TESTS_OUTPUT/target"; ln -s target "$RUN_TESTS_OUTPUT/results.tsv"\n'
records_fake sort '
if [[ $# == 4 && $1 == -t && $2 == $(printf "\t") && $3 == -k1,1nr && $4 == -k2,2n ]]; then
    reached order
    cat
    exit 0
fi
[[ $# == 4 && $1 == -n && $2 == -o && $3 == "$CASE_DIR/out/results.tsv" && $4 == "$3" ]] || unexpected "$@"
reached final' order final
records_run 'a link to the right results' 2
records_says stderr 'out/results.tsv is a link, so it was not compared'
records_says stderr 'out/results.tsv as incomplete'
records_rows '1:0 '
records_new ': > "$RUN_TESTS_OUTPUT/target"; ln -s target "$RUN_TESTS_OUTPUT/failures.txt"; exit 3\n'
records_run 'a link to the right failures' 2
records_says stderr 'out/failures.txt is a link, so it was not compared'
records_says stderr 'out/failures.txt as incomplete'
records_rows '1:3 '
# Names that the runner never uses for a record.
records_new 'for name in note 0 01 1x; do : > "$RUN_TESTS_OUTPUT/$name.done"; : > "$RUN_TESTS_OUTPUT/$name.done.next"; done\n'
records_run 'files whose names are not those of records' 0
records_rows '1:0 '
[[ -f $records_dir/out/note.done && -f $records_dir/out/01.done.next ]] || fail "$records_name: its files are not there"
# A record of no command, with no glob setting in the copied runner's environment, and with each of three.
for left in 9.done 9.done.next; do
    for setting in 'no glob setting' noglob failglob GLOBIGNORE; do
        records_new ": > \"\$RUN_TESTS_OUTPUT/$left\"\\n"
        case $setting in
            noglob) settings=(SHELLOPTS=noglob) ;;
            failglob) settings=(BASHOPTS=failglob) ;;
            GLOBIGNORE) settings=("GLOBIGNORE=$records_dir/out/$left") ;;
            *) settings=() ;;
        esac
        records_run "a record of no command, $left, with $setting" 2 ${settings[@]+"${settings[@]}"}
        records_says stderr "a record is left over: $records_dir/out/$left"
        records_one_error
    done
done
records_new 'echo one\n'
records_run 'a pass with failglob' 0 BASHOPTS=failglob

# The history in the copied tree, for a recipe from the fake make. This dirname gives the history's directory and then fails. Its
# first call, for the project, is valid.
records_history=$records_tree/build/test-results/suite-history.tsv
records_new 'echo one\n'
records_make
records_fake dirname '
if [[ $# == 2 && $1 == -- && $2 == "$CASE_TREE/tools/run-tests.sh" ]]; then
    reached project
    printf "%s\n" "$CASE_TREE/tools"
    exit 0
fi
[[ $# == 1 && $1 == "$CASE_TREE/build/test-results/suite-history.tsv" ]] || unexpected "$@"
reached history
printf -v text "%s\n" "${1%/*}"
printf -v planned_text "%s\n" "$CASE_TREE/build/test-results"
output "$text" "$planned_text" 1' project history output
records_run 'a dirname of the history that fails' 2 RUN_TESTS_COMMANDS= MAKE_STATUS=0
records_says stderr 'cannot find the directory of the history'
records_one_error
[[ ! -e ${records_history%/*} ]] || fail "$records_name: the history changed"
# A run that leaves out a command does not make a history. (The checks before and after it also find a link to
# nothing.)
records_name='before the run that excludes a command, with no history'
[[ ! -e ${records_history%/*} && ! -L ${records_history%/*} ]] || fail "$records_name: something is at the history's directory"
records_new 'echo one\necho two\n'
records_make
records_run 'a run that excludes a command, with no history' 0 RUN_TESTS_COMMANDS= MAKE_STATUS=0 'RUN_TESTS_EXCLUDE=^echo one$'
grep -E '^1 passed, 0 failed in ' "$records_stdout" > /dev/null || fail "$records_name: its total is not one pass" "$records_stdout"
records_rows '2:0 '
records_rows '2:echo two ' 4
[[ ! -e $records_dir/out/1.log && ! -L $records_dir/out/1.log ]] || fail "$records_name: the excluded command has a log"
[[ ! -e ${records_history%/*} && ! -L ${records_history%/*} ]] || fail "$records_name: something is at the history's directory"
records_new 'echo one\n'
records_make
records_run 'a valid whole run, which updates the history' 0 RUN_TESTS_COMMANDS= MAKE_STATUS=0
records_rows '1:0 '
cmp -s "$records_dir/out/results.tsv" "$records_history" || fail "$records_name: the history is not its results"
# An error before the update of a history that is already there.
records_before=$records_dir/out/results.tsv
records_new ': > "$RUN_TESTS_OUTPUT/9.done"\n'
records_make
records_run 'a whole run with an error before the update of the history' 2 RUN_TESTS_COMMANDS= MAKE_STATUS=0
records_says stderr "a record is left over: $records_dir/out/9.done"
records_one_error
records_rows '1:0 '
cmp -s "$records_before" "$records_history" || fail "$records_name: the history changed"
# A run that leaves out a command also leaves a history that is there as it was. Its own results have another command, so they
# must differ from the history, also when the time and the CPU seconds are the same.
records_new 'echo one\necho two\n'
records_make
records_name='before the run that excludes a command, with a history'
[[ -f $records_history && ! -L $records_history ]] || fail "$records_name: the history is not a plain file"
cp "$records_history" "$records_dir/history" || fail "$records_name: the history could not be copied"
cmp -s "$records_history" "$records_dir/history" || fail "$records_name: the copy of the history is not the same"
records_run 'a run that excludes a command, with a history' 0 RUN_TESTS_COMMANDS= MAKE_STATUS=0 'RUN_TESTS_EXCLUDE=^echo one$'
grep -E '^1 passed, 0 failed in ' "$records_stdout" > /dev/null || fail "$records_name: its total is not one pass" "$records_stdout"
records_rows '2:0 '
records_rows '2:echo two ' 4
[[ ! -e $records_dir/out/1.log && ! -L $records_dir/out/1.log ]] || fail "$records_name: the excluded command has a log"
how=0
cmp -s "$records_dir/out/results.tsv" "$records_dir/history" || how=$?
[[ $how == 1 ]] || fail "$records_name: its results are the same as the history before it, or cmp failed (status $how)"
[[ -f $records_history && ! -L $records_history ]] || fail "$records_name: the history is not a plain file"
cmp -s "$records_dir/history" "$records_history" || fail "$records_name: the history changed"
echo "run-tests bookkeeping: $records_starts more runs ended as they should ($records_count more made-up command lists were made; some of these runs did not use theirs)"
