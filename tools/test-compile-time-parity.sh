#!/usr/bin/env bash
# Compile-time parity: a computation evaluated under `#` must print exactly what
# the same computation prints at run time, in every compile-time evaluation mode.
#
#   tools/test-compile-time-parity.sh [compiler]
#
# Cases:
#   probes   tests/cases/parity/<name>.ab or <name>/main.ab, each defining
#            parityValue(): T and, unless T is string, parityShow(value: T): string.
#            runtime:      print(parityShow(parityValue()))
#            compile time: val staged = #parityValue(); print(parityShow(staged))
#   modules  every tests/cases/modules program whose main returns int: the program
#            as is, against its main renamed and evaluated under `#`
#            (fun main: int = #parityMainBody()). Exit codes and output must match.
#
# A case's run-time side is built and run once, whatever the modes (once per
# mode when the program's own sources hold compile-time code, which runs while
# it builds), and each mode's `#` side is compared with it in the same
# directory.
#
# Environment:
#   PARITY_MODES    ABLA_COMPILE_EVAL modes to run (default "interp"; "interp
#                   auto" runs both in one pass; `auto` is the compiler's
#                   default tier)
#   PARITY_SET      probes | modules | all (default all)
#   PARITY_FILTER   extended regex on case names (default: every case). A filter that selects no case fails.
#   PARITY_JOBS     cases built at once (default: the number of CPUs; 2 under tools/run-tests.sh)
#   PARITY_SECONDS  wall limit per compile and per run (default 120)
#   PARITY_KNOWN_TIMEOUT_SECONDS
#                   the limit instead for a side expected (PARITY_EXPECT) never
#                   to finish: a `#` side expected to end in timeout or
#                   interp-threads, and a run-time side whose case is expected
#                   to end in runtime-skipped in every mode run (default 20)
#   PARITY_KNOWN_STEP_LIMIT
#                   the interpreter's step limit (ABLA_EVAL_STEP_LIMIT) for a
#                   `#` side expected to end in interp-steps (default 5000000,
#                   a tenth of the interpreter's own)
#   PARITY_EXPECT   a file of "<mode> <case> [<status>]" lines that must end with
#                   that status, `pass` when there is none (default
#                   tests/cases/parity/expected-pass.txt); the script fails when
#                   one of them doesn't, and lists cases that newly pass.
#   PARITY_NEGATIVE a file of module cases not run, whose run-time build is
#                   meant to fail (default tests/cases/parity/negative.txt)
#   PARITY_LIST_ONLY
#                   set: print the selected cases ("<kind> <name> <source>")
#                   and stop (tools/test-compile-time-parity-guard.sh)
#   PARITY_OUTPUT   the results directory (default build/compile-time-parity);
#                   emptied first, so runs at the same time each need their own
#   PARITY_ORDER    a file of case names started before the others, slowest
#                   first (default tests/cases/parity/slow-first.txt)
#   PARITY_LONG_BUILDS
#                   a file of case names whose sides get three times PARITY_SECONDS
#                   (default tests/cases/parity/long-builds.txt)
#   PARITY_BACKEND_BUILDS
#                   a file of case names whose sides get five times PARITY_SECONDS
#                   (default tests/cases/parity/backend-builds.txt)
#   PARITY_GRANTS   a file of module cases and the compile capabilities their `#` side starts with, so a long build
#                   is not built again for each it is denied (default tests/cases/parity/grants.txt)
#   PARITY_BUILD_FLAGS
#                   more flags for every build of both sides (`--fast` builds
#                   each program without the optimizer, in about half the
#                   time). Default: none, a release (O2) build. Under --fast
#                   parity no longer covers a miscompile only the optimizer
#                   makes, so a change to the backend or code generation runs
#                   it without the flag
#
# Results: <output>/results.tsv (case, mode, status, detail, then the seconds
# the mode's `#` side took and the seconds the run-time side it was compared
# with took), one directory per case and mode with both programs, their output and
# the logs.
# Status: pass | mismatch | compile-failed | runtime-skipped (the program itself
# doesn't build here or doesn't finish) | timeout | interp-threads (a timeout
# under the interpreter in a program that starts a thread: its body runs only
# when awaited, docs/compile-time.md#threads-at-compile-time) | interp-memory
# (the program measures or resets its heap, which the interpreter doesn't have) |
# interp-steps (the interpreter ran past its step limit; the same `#` code
# under ABLA_COMPILE_EVAL=jit finishes and matches) | host-dependent and
# interp-timing (listed below with the reason, differing by design: what the
# case reports is the process it runs in, which under `#` is the compiler; or
# the case keeps real-time deadlines the interpreter can't meet) | same-panic (the program panics at run time and
# its `#` evaluation stops with the same panic: E_CT_PANIC, or the evaluator's
# own code for it, with the same message; or the compiler itself dies of that panic
# when the native slice runs out of memory: "panic: out of memory ...").
set -uo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
modes=${PARITY_MODES:-interp}
set_name=${PARITY_SET:-all}
filter=${PARITY_FILTER:-}
# Under the suite (tools/run-tests.sh sets ABLA_SUITE_JOBS), 2 at once beside its other jobs; else one per CPU.
default_jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
[[ -z ${ABLA_SUITE_JOBS:-} ]] || default_jobs=2
jobs=${PARITY_JOBS:-$default_jobs}
seconds=${PARITY_SECONDS:-120}
# When the suite runs more jobs than the runner has CPUs, every side gets twice its wall limit and the compiler calls beneath it
# (tools/suite-wall-limit.sh) 1800 s: lowered-ir-cache's run-time build is 74 s on eight free CPUs with the static compiler (157 CPU seconds, one
# codegen job), and in the v0.2.81 release run (static shard 3, run 47435258768) it was ended at its 600 s limit under the shard's load.
source "$project_root/tools/suite-wall-limit.sh"
if [[ -z ${PARITY_SECONDS:-} && ${ABLA_SUITE_JOBS:-0} =~ ^[1-9][0-9]*$ ]] &&
    (( ABLA_SUITE_JOBS > $(suite_cpu_count "$ABLA_SUITE_JOBS") )); then
    seconds=$((seconds * 2))
    extend_suite_wall_limit "compile-time parity" 1800 600 >&2
    echo "compile-time parity: $ABLA_SUITE_JOBS suite jobs on $(suite_cpu_count "$ABLA_SUITE_JOBS") CPUs, $seconds s a side" >&2
fi
known_timeout_seconds=${PARITY_KNOWN_TIMEOUT_SECONDS:-20}
known_step_limit=${PARITY_KNOWN_STEP_LIMIT:-5000000}
expect=${PARITY_EXPECT:-$project_root/tests/cases/parity/expected-pass.txt}
output=${PARITY_OUTPUT:-$project_root/build/compile-time-parity}
order=${PARITY_ORDER:-$project_root/tests/cases/parity/slow-first.txt}
long_builds=${PARITY_LONG_BUILDS:-$project_root/tests/cases/parity/long-builds.txt}
backend_builds=${PARITY_BACKEND_BUILDS:-$project_root/tests/cases/parity/backend-builds.txt}
grants=${PARITY_GRANTS:-$project_root/tests/cases/parity/grants.txt}
build_flags=${PARITY_BUILD_FLAGS:-}
[[ $output == /* ]] || output=$PWD/$output
export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}

negative=${PARITY_NEGATIVE:-$project_root/tests/cases/parity/negative.txt}
negative_names=" $(awk '$1 != "" && $1 !~ /^#/ { print $1 }' "$negative" 2>/dev/null | tr '\n' ' ') "

# The expectations, one "<mode> <case> <status>" line each (a `#` starts a comment, on a line or after its words).
expected=""
if [[ -f $expect ]]; then
    expected=$(sed 's/#.*//' "$expect" | awk '$1 != "" { print $1, $2, ($3 == "" ? "pass" : $3) }')
fi

# Lists "<kind> <name> <source>" for every selected case: not the negative ones
# (PARITY_NEGATIVE, default tests/cases/parity/negative.txt), programs whose
# run-time build is meant to fail.
list_cases() {
    local source name
    if [[ $set_name == all || $set_name == probes ]]; then
        for source in "$project_root"/tests/cases/parity/*.ab \
            "$project_root"/tests/cases/parity/*/main.ab; do
            [[ -f $source ]] || continue
            name=${source#"$project_root"/tests/cases/parity/}
            name=probe/${name%/main.ab}
            name=${name%.ab}
            printf 'probe %s %s\n' "$name" "$source"
        done
    fi
    if [[ $set_name == all || $set_name == modules ]]; then
        for source in "$project_root"/tests/cases/modules/*.ab; do
            name=$(basename "$source" .ab)
            [[ $name == invalid-* ]] && continue
            grep -qE '^(trusted )?fun main(\(\))?: int' "$source" || continue
            [[ $negative_names == *" module/$name "* ]] && continue
            printf 'module module/%s %s\n' "$name" "$source"
        done
    fi
}

# Select once for listing and running. Check before clearing the previous results.
cases=$(list_cases | while read -r kind name source; do
    [[ -z $filter || $name =~ $filter ]] || continue
    printf '%s %s %s\n' "$kind" "$name" "$source"
done)
if [[ -z $cases && -n $filter ]]; then
    printf "compile-time parity: PARITY_FILTER '%s' selected no cases\n" "$filter" >&2
    if [[ $set_name == all || $set_name == modules ]]; then
        for name in $negative_names; do
            if [[ $name =~ $filter ]]; then
                printf '  %s is excluded by %s (its run-time build is expected to fail)\n' "$name" "$negative" >&2
            fi
        done
    fi
    exit 1
fi

# PARITY_LIST_ONLY=1: print the cases ("<kind> <name> <source>") and stop
# (tools/test-compile-time-parity-guard.sh reads them).
if [[ -n ${PARITY_LIST_ONLY:-} ]]; then
    [[ -z $cases ]] || printf '%s\n' "$cases"
    exit 0
fi

rm -rf "$output"
mkdir -p "$output/cases" "$output/work"

# The first diagnostic of a failed compile, without positions.
first_error() {
    grep -m1 -E '^error\[' "$1" 2>/dev/null |
        sed -E 's/ at [0-9]+:[0-9]+//g; s/[[:space:]]+$//' | cut -c1-200
}

limited() { # run with the wall/CPU bound of the side; 124 = timed out
    ABLA_MAX_SECONDS=$side_seconds ABLA_MAX_CPU_SECONDS=$side_seconds \
        "$project_root/tools/run-limited.sh" "$@"
}

expected_status() { # mode name
    awk -v m="$1" -v n="$2" '$1 == m && $2 == n { print $3; exit }' <<<"$expected"
}

# Builds and runs one program in its case directory; writes <tag>.out (stdout of
# the compiler, then of the program, then the exit status) and <tag>.err.
build_and_run() { # dir tag entry mode
    local dir=$1 tag=$2 entry=$3 mode=$4 status flags=$build_flags
    # A case that tests flat name resolution says so in a line `// imports: flat` and builds flat, as every other
    # harness that builds it does (tests/abla-tests.json passes --flat-imports).
    if grep -qx '// imports: flat' "$dir/$entry"; then flags="$flags --flat-imports"; fi
    (
        cd "$dir" || exit 1
        # Through the runner, whatever $compiler is: a bare compiler binary
        # bounds nothing itself (only the repository launcher does), with the
        # launcher's memory default. Only the executable runs, so a release
        # build skips its relocatable object sidecar (ABLA_NO_SIDECAR), a
        # second optimization and code generation of the whole program.
        # No standard input: a child process compile-time code starts (`openssl req` in tls) inherits the
        # compiler's, and the harness's may be a pipe that never ends.
        ABLA_NO_SIDECAR=1 \
        ABLA_COMPILE_EVAL=$mode ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096} \
            limited "$compiler" --diagnostic-format=legacy build "$entry" -o "$tag.program" --no-cache $flags \
            >"$tag.compiler.out" 2>"$tag.err" </dev/null
    )
    status=$?
    if [[ $status -ne 0 ]]; then
        # Straight into the case's directory: cases build in parallel, and a
        # status written beside the harness could be taken by another case.
        echo "build $status" >"$dir/$tag.status"
        return
    fi
    (
        cd "$dir" || exit 1
        limited "./$tag.program" >"$tag.program.out" 2>"$tag.program.err" </dev/null
        echo "exit $?" >"$tag.status"
        cat "$tag.compiler.out" "$tag.program.out" "$tag.status" >"$tag.out"
    )
}

# Cases whose two sides differ (or agree) by design, in the modes given ("*"
# for all), with the status they get and why, whether or not the `#` side
# builds ("<case>\t<modes>\t<status>\t<reason>"; docs/compile-time.md).
by_design='module/proc-self-exe	*	host-dependent	reads its own executable (/proc/self/exe): under `#` that is the compiler
module/unsafe-boundary	*	host-dependent	calls its own @export functions through dlsym: they exist only in the running program, not in the compiler
module/websocket-server-protocol	interp	interp-timing	forks clients with 100 ms ping / 3 s idle deadlines the interpreter cannot meet (passes under jit)
module/http-async	interp	interp-timing	the interpreted child builds the 200 KB /big body byte by byte and misses the client timeout (passes under jit)
module/tls-live	interp	interp-timing	fetches https://example.com/ over the internet with a 15 s client timeout (httpsClient, 15000): the interpreted TLS handshake takes longer than that on a slow core, so the client gives up (exit 1) before the step limit; it needs the internet (passes under jit)
module/bootstrap-subparser-handler	interp	interp-memory	interprets the compiler'"'"'s evaluator, whose name lookups read raw memory since 82e192868 (the region slot in bootstrapCtRegionActive, name hashing in bootstrapHashNameBytes): the interpreter has no raw memory (passes under jit and auto)'

by_design_status() { # name mode
    awk -F'\t' -v n="$1" -v m="$2" '$1 == n && ($2 == "*" || $2 == m) { print $3 }' <<<"$by_design"
}

by_design_reason() { # name mode
    awk -F'\t' -v n="$1" -v m="$2" '$1 == n && ($2 == "*" || $2 == m) { print $4 }' <<<"$by_design"
}

# Whether `source` or a file it imports by a relative path has a line matching
# the extended regex `pattern`.
sources_match() { # pattern source
    local pattern=$1 pending=("$2") seen="" file
    while ((${#pending[@]} > 0)); do
        file=${pending[0]}
        pending=("${pending[@]:1}")
        [[ -f $file && " $seen " != *" $file "* ]] || continue
        seen="$seen $file"
        grep -qE "$pattern" "$file" && return 0
        local imported
        while IFS= read -r imported; do
            pending+=("$(cd "$(dirname "$file")" && pwd)/$imported")
        done < <(sed -n 's/^import "\(\.\{0,2\}\/\{0,1\}[^"]*\.ab\)".*/\1/p' "$file")
    done
    return 1
}

# Whether `source` or a file it imports by a relative path starts a thread.
starts_thread() { # source
    sources_match 'thread \{' "$1"
}

# Whether the program's own sources hold compile-time code (`#`, a subparser
# block), which runs while the run-time side builds too, under the mode's
# evaluator: such a case builds its run-time side once per mode.
has_compile_time_code() { # source
    sources_match '#[A-Za-z_({]|[$][a-z][A-Za-z0-9]* *[{]' "$1"
}

# The directory a case's two sides build in. A module case's copy of
# tests/cases/modules sits at the same depth under its work directory as in the
# repository, beside links to the repository's other top-level directories, so
# a case that imports `../../../src/…` or `../../../examples/…` (the compiler's
# own modules) finds them.
case_dir() { # kind name
    if [[ $1 == module ]]; then
        printf '%s\n' "$output/work/$2/tests/cases/modules"
    else
        printf '%s\n' "$output/work/$2"
    fi
}

# Runs one case: its run-time side (once, unless it has compile-time code),
# then each mode's `#` side against it, all in one work directory (so every
# side sees the same paths), whose files are then published to
# <output>/cases/<mode>/<name>.
# The wall limit of a side of case `name`: PARITY_SECONDS, three times that for a case in PARITY_LONG_BUILDS (a
# file of case names, one a line; `#` starts a comment), whose builds are long by nature (a program that imports
# the compiler's own sources builds in about a minute alone, and past the limit under a loaded suite), and five times
# for one in PARITY_BACKEND_BUILDS, which imports the compiler's LLVM backend (about three minutes alone).
case_seconds() { # name
    if [[ -f $backend_builds ]] && grep -qxF "$1" "$backend_builds"; then echo $((seconds * 5))
    elif [[ -f $long_builds ]] && grep -qxF "$1" "$long_builds"; then echo $((seconds * 3))
    else echo "$seconds"; fi
}

run_case() { # kind name source
    local kind=$1 name=$2 source=$3
    local dir mode want side_seconds=$(case_seconds "$name") started
    dir=$(case_dir "$kind" "$name")
    mkdir -p "$dir"
    if [[ $kind == module ]]; then
        local top
        for top in "$project_root"/*; do
            [[ -d $top && ${top##*/} != tests && ${top##*/} != build ]] || continue
            ln -s "$top" "$output/work/$name/${top##*/}"
        done
    fi
    if [[ $kind == probe ]]; then
        if [[ $(basename "$source") == main.ab ]]; then
            cp -R "$(dirname "$source")/." "$dir/"
        else
            cp "$source" "$dir/"
        fi
        local body
        body=$(cat "$source")
        local show='parityValue()'
        local staged='parityStaged'
        if grep -qE '^fun parityShow' "$source"; then
            show='parityShow(parityValue())'
            staged='parityShow(parityStaged)'
        fi
        printf 'import "abla/io"\n%s\n\nfun main: int {\n    print(%s)\n    0\n}\n' \
            "$body" "$show" >"$dir/runtime.ab"
        printf 'import "abla/io"\n%s\n\nval parityStaged = #parityValue()\n\nfun main: int {\n    print(%s)\n    0\n}\n' \
            "$body" "$staged" >"$dir/staged.ab"
    else
        # Modules import their siblings by relative path, so both variants sit
        # in a copy of the whole directory.
        cp -R "$project_root/tests/cases/modules/." "$dir/"
        local base
        base=$(basename "$source" .ab)
        cp "$source" "$dir/runtime.ab"
        # A trusted main (one that calls trusted-only functions, such as memoryReset) stays trusted, and so does the main
        # that runs it at compile time.
        sed -E 's/^(trusted )?fun main(\(\))?: int/\1fun parityMainBody(): int/' "$source" >"$dir/staged.ab"
        local trusted=''
        grep -qE '^trusted fun main(\(\))?: int' "$source" && trusted='trusted '
        printf '\n%sfun main: int = #parityMainBody()\n' "$trusted" >>"$dir/staged.ab"
        rm -f "$dir/$base.ab"
    fi
    cp "$dir/staged.ab" "$dir/.staged.pristine"
    # A run-time side expected to be skipped in every mode (a server waiting
    # for clients) only needs to show it doesn't finish.
    for mode in $modes; do
        want=$(expected_status "$mode" "$name")
        if [[ $want != runtime-skipped ]]; then
            side_seconds=$(case_seconds "$name")
            break
        fi
        side_seconds=$known_timeout_seconds
    done
    # (case_grants: the compile capabilities the case's earlier modes granted, run_mode's start in the next; the first
    # starts with the case's PARITY_GRANTS row.)
    local per_mode=false built=false runtime_seconds=0 case_grants=""
    if [[ $kind == module && -f $grants ]]; then
        case_grants=$(awk -v n="$name" '$1 == n { $1 = ""; sub(/^ +/, ""); print; exit }' "$grants")
    fi
    has_compile_time_code "$source" && per_mode=true
    for mode in $modes; do
        if ! $built || $per_mode; then
            # (Removed, not overwritten: the last mode's directory links them.)
            find "$dir" -mindepth 1 -maxdepth 1 -name 'runtime.*' ! -name runtime.ab -exec rm -rf {} +
            started=$SECONDS
            build_and_run "$dir" runtime runtime.ab "$mode"
            runtime_seconds=$((SECONDS - started))
            built=true
        fi
        started=$SECONDS
        run_mode "$kind" "$name" "$source" "$mode"
        publish_mode "$kind" "$name" "$mode" $((SECONDS - started)) "$runtime_seconds"
    done
    rm -rf "${output:?}/work/$name"
}

# Grants the module case in `dir` its compile `capabilities` (space-separated): its abla.toml asks for them and its `#`
# side grants them; staged.ungranted.ab keeps the side as staged.
grant_staged() { # dir capabilities
    local dir=$1 list="" actions="" capability
    for capability in $2; do
        list="${list:+$list, }\"$capability\""
        actions="$actions#compilerGrant(\"$capability\")\n"
    done
    printf 'compileCapabilities = [%s]\n' "$list" >"$dir/abla.toml"
    [[ -f "$dir/staged.ungranted.ab" ]] || cp "$dir/staged.ab" "$dir/staged.ungranted.ab"
    { printf 'import "abla/compiler"\n%b' "$actions"
      cat "$dir/staged.ungranted.ab"; } >"$dir/staged.ab"
}

# Compares one mode's `#` side with the run-time side; sets status and detail.
run_mode() { # kind name source mode
    local kind=$1 name=$2 source=$3 mode=$4
    local dir granted="" side_seconds=$(case_seconds "$name")
    dir=$(case_dir "$kind" "$name")
    # A `#` side expected never to finish only needs to show that it doesn't,
    # and one expected past the interpreter's step limit to pass a lower one
    # (ABLA_EVAL_STEP_LIMIT overrides it): either way the status is the same.
    case $(expected_status "$mode" "$name") in
        timeout | interp-threads) side_seconds=$known_timeout_seconds ;;
        interp-steps) local -x ABLA_EVAL_STEP_LIMIT=$known_step_limit ;;
    esac
    # A program that doesn't build, or doesn't finish (a server waiting for
    # clients), has no run-time result to compare.
    if [[ $(cat "$dir/runtime.status") != "exit 0" && $kind == probe ]] ||
        [[ $(cat "$dir/runtime.status") == build* ]] ||
        [[ $(cat "$dir/runtime.status") == "exit 124" ]]; then
        status=runtime-skipped
        detail="runtime $(cat "$dir/runtime.status"): $(first_error "$dir/runtime.err")"
    else
        local capabilities="" round=0
        # A case's later modes start with the grants its earlier ones found (case_grants, run_case): the evaluation is
        # denied one capability a build, so each mode found them again (lowered-ir-cache: nine builds). A mode still
        # adds any its own evaluation is denied.
        if [[ $kind == module && -n ${case_grants:-} ]]; then
            capabilities=$case_grants
            grant_staged "$dir" "$capabilities"
            granted=" (granted ${capabilities// /, })"
        fi
        build_and_run "$dir" staged staged.ab "$mode"
        # Compile-time code reaches files, the clock, the environment or native
        # code only with a grant (docs/compile-time.md#capabilities-files-
        # environment-processes-network). A module case denied nothing but
        # capabilities asks for those, and again for any the grant uncovers.
        if [[ $kind == module ]]; then
            # (A denial the static analysis missed comes from the evaluation: E_COMPILE_NATIVE_DENIED, "needs the
            # `clock` compile capability".)
            local denial='^error\[(E_SEMANTIC\]: compile.effect-denied:|E_COMPILE_NATIVE_DENIED\]: .* needs the `[a-z.]*` compile capability)'
            while [[ $(cat "$dir/staged.status") == build* && $round -lt 8 ]] &&
                grep -Eq "$denial" "$dir/staged.err" &&
                ! grep -Evq "$denial" <<<"$(grep '^error' "$dir/staged.err")"; do
                local denied
                denied=$( { sed -n 's/^error\[E_SEMANTIC\]: compile.effect-denied:\([a-z.]*\).*/\1/p' "$dir/staged.err"
                    sed -n 's/^error\[E_COMPILE_NATIVE_DENIED\]: .* needs the `\([a-z.]*\)` compile capability.*/\1/p' \
                        "$dir/staged.err"; } | sort -u)
                local added=false capability
                for capability in $denied; do
                    [[ " $capabilities " == *" $capability "* ]] && continue
                    capabilities="${capabilities:+$capabilities }$capability"
                    added=true
                done
                $added || break
                grant_staged "$dir" "$capabilities"
                granted=" (granted ${capabilities// /, })"
                build_and_run "$dir" staged staged.ab "$mode"
                round=$((round + 1))
            done
            case_grants=$capabilities
        fi
        case $(cat "$dir/staged.status") in
            "build 124" | "build 137" | "build 152")
                status=timeout
                detail="compile-time evaluation exceeded ${side_seconds}s"
                # The interpreter runs a thread's body when it is awaited, so a
                # program that waits on its own thread first can't finish there.
                if [[ $mode == interp ]] && starts_thread "$source"; then
                    status=interp-threads
                    detail="waits on a thread the interpreter runs only at await"
                fi
                # A jit site that falls back to the interpreter (by_design names why) waits the same way.
                if [[ $(by_design_status "$name" "$mode") == interp-threads ]]; then
                    status=interp-threads
                    detail=$(by_design_reason "$name" "$mode")
                fi
                ;;
            build*)
                status=compile-failed
                detail=$(first_error "$dir/staged.err")
                [[ -n $detail ]] || detail=$(tail -n1 "$dir/staged.err" | cut -c1-200)
                if [[ -n $(by_design_status "$name" "$mode") ]]; then
                    status=$(by_design_status "$name" "$mode")
                    detail="$(by_design_reason "$name" "$mode") ($detail)"
                fi
                # The runtime memory API has no heap to measure in the
                # interpreter (docs/compile-time.md).
                # (auto, the default, interprets the sites the native tier refuses and passes it leaves alone.)
                if [[ $mode != jit ]] &&
                    grep -q '^error\[E_EVAL_MEMORY_UNAVAILABLE\]' "$dir/staged.err"; then
                    status=interp-memory
                fi
                # A panic at run time is the same panic under `#`.
                if [[ $(cat "$dir/runtime.status") == "exit 101" ]]; then
                    local panic staged_panic
                    panic=$(sed -n 's/^panic: //p' "$dir/runtime.program.err" | head -1)
                    staged_panic=$(sed -E -n 's/^error\[(E_CT_PANIC|E_EVAL_OUT_OF_BOUNDS|E_EVAL_DIVISION_BY_ZERO)\]: //p' \
                        "$dir/staged.err" | head -1)
                    # Native code that runs out of memory takes the compiler down with the program's own panic (the slice
                    # is the program's code in the compiler's process): the compiler's last words are the panic.
                    [[ -n $staged_panic ]] || staged_panic=$(sed -n 's/^panic: //p' "$dir/staged.err" | head -1)
                    if [[ -n $panic && $panic == "$staged_panic" ]]; then
                        status=same-panic
                        detail="panics at run time and under \`#\`: $panic"
                    fi
                fi
                # Past the interpreter's step limit: the same code natively.
                # (auto, the default, interprets the sites the native tier refuses and passes it leaves alone.)
                if [[ $mode != jit ]] &&
                    grep -q '^error\[E_EVAL_STEP_LIMIT\]' "$dir/staged.err"; then
                    build_and_run "$dir" staged-jit staged.ab jit
                    if [[ $(cat "$dir/staged-jit.status") != build* ]] &&
                        cmp -s "$dir/runtime.out" "$dir/staged-jit.out"; then
                        status=interp-steps
                        detail="past the interpreter's step limit; passes with ABLA_COMPILE_EVAL=jit"
                    fi
                fi
                ;;
            *)
                if [[ -n $(by_design_status "$name" "$mode") ]]; then
                    status=$(by_design_status "$name" "$mode")
                    detail="$(by_design_reason "$name" "$mode")${granted:-}"
                elif cmp -s "$dir/runtime.out" "$dir/staged.out"; then
                    status=pass
                    detail="${granted:-}"
                else
                    status=mismatch
                    detail="runtime $(tr '\n' ' ' <"$dir/runtime.out" | cut -c1-90)| staged $(tr '\n' ' ' <"$dir/staged.out" | cut -c1-90)"
                fi
                ;;
        esac
    fi
}

# Moves the mode's results out of the work directory and readies it for the
# next mode: the `#` side's files go, its source comes back unedited.
publish_mode() { # kind name mode seconds runtime-seconds
    local kind=$1 name=$2 mode=$3
    local dir target=$output/cases/$3/$2 entry
    dir=$(case_dir "$kind" "$name")
    mkdir -p "$target"
    # Keep only what a failure needs: of a module case, its two sides and its
    # grant, not the copy of the module tree beside them (hundreds of files,
    # once looked at one by one, seconds a case).
    local entries=("$dir"/* "$dir"/.[!.]*)
    [[ $kind == module ]] && entries=("$dir"/runtime* "$dir"/staged* "$dir"/abla.toml)
    for entry in "${entries[@]}"; do
        [[ -e $entry && ${entry##*/} != .staged.pristine ]] || continue
        # (A link: the run-time side's files are shared by every mode.)
        if [[ -f $entry ]]; then
            ln "$entry" "$target/" || cp -p "$entry" "$target/"
        else
            cp -R "$entry" "$target/"
        fi
    done
    rm -f "$dir"/staged.* "$dir"/staged-jit.*
    [[ $kind == module ]] && rm -f "$dir/abla.toml"
    cp "$dir/.staged.pristine" "$dir/staged.ab"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$mode" "$status" "$detail" "$4" "$5" >"$target/result.tsv"
    printf '%-14s %-8s %s %s\n' "$status" "$mode" "$name" "${detail:0:120}"
}
export -f run_case run_mode grant_staged publish_mode build_and_run first_error limited case_dir \
    expected_status by_design_status by_design_reason sources_match starts_thread \
    has_compile_time_code case_seconds
export output compiler seconds long_builds backend_builds grants known_timeout_seconds known_step_limit modes expected project_root \
    by_design build_flags

# The cases known to take longest start first (PARITY_ORDER, a file of case
# names, slowest first), so none of them is left running alone at the end;
# the order changes no result.
ordered_cases() {
    local first name
    first=$(awk '$1 != "" && $1 !~ /^#/ { print $1 }' "$order" 2>/dev/null)
    for name in $first; do
        awk -v n="$name" '$2 == n' <<<"$cases"
    done
    awk -v first=" $(tr '\n' ' ' <<<"$first")" 'index(first, " " $2 " ") == 0' <<<"$cases"
}

# Some xargs implementations run the command once even on empty input.
if [[ -n $cases ]]; then
    ordered_cases | while read -r kind name source; do
        printf '%s\0%s\0%s\0' "$kind" "$name" "$source"
    done | xargs -0 -n3 -P "$jobs" bash -c 'run_case "$@"' run_case
fi
rm -rf "$output/work"

find "$output/cases" -name result.tsv -exec cat {} + | sort >"$output/results.tsv"

echo
for mode in $modes; do
    printf '%s:' "$mode"
    for status in pass mismatch compile-failed timeout interp-threads interp-memory interp-steps interp-timing host-dependent same-panic runtime-skipped; do
        printf ' %s %d' "$status" \
            "$(awk -F'\t' -v m="$mode" -v s="$status" '$2 == m && $3 == s' \
                "$output/results.tsv" | wc -l | tr -d ' ')"
    done
    echo
done

failed=0
if [[ -f $expect ]]; then
    while read -r mode name want _; do
        [[ -z $mode ]] && continue
        want=${want:-pass}
        [[ " $modes " == *" $mode "* ]] || continue
        [[ -z $filter || $name =~ $filter ]] || continue
        # Only the cases this run selected.
        [[ -n $(awk -F'\t' -v m="$mode" -v n="$name" '$1 == n && $2 == m' \
            "$output/results.tsv") ]] || continue
        if [[ -z $(awk -F'\t' -v m="$mode" -v n="$name" -v w="$want" '$1 == n && $2 == m && $3 == w' \
            "$output/results.tsv") ]]; then
            echo "REGRESSED: $mode $name (expected $want)"
            failed=1
        fi
    done < <(sed 's/#.*//' "$expect")
    awk -F'\t' '$3 == "pass" { print $2 " " $1 }' "$output/results.tsv" |
        while read -r line; do
            grep -qE "^$line( pass)? *(#.*)?$" "$expect" || echo "newly passing: $line"
        done
fi
echo "results: $output/results.tsv"
exit "$failed"
