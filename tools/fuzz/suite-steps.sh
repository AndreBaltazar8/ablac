#!/usr/bin/env bash
# The fuzz suite's steps, one per call: tools/fuzz/suite-steps.sh STEP COMPILER. suite.sh has the list and the seeds, and
# runs each through quiet-step.sh.
set -euo pipefail
step=$1
compiler=$2
cd "$(dirname -- "${BASH_SOURCE[0]}")/../.."
fuzz() { tools/fuzz/run --compiler "$compiler" "$@"; }
controls=build/fuzz-abla/controls

case $step in
    selftest)
        fuzz --selftest
        ;;
    control-minimise)
        fuzz --control-minimise
        ;;
    control-oracle-status)
        controls=build/fuzz-abla/controls
        mkdir -p "$controls"
        printf 'import "abla/io"\n\n@export("run")\nfun run(): int {\n    println("c0=FUZZ_ORACLE_FAILURE:control")\n    0\n}\n\nfun main: int = run()\n' \
            > "$controls/oracle.ab"
        printf 'import "abla/io"\n\n@export("run")\nfun run(): int {\n    println("c0=1")\n    3\n}\n\nfun main: int = run()\n' \
            > "$controls/status.ab"
        if output=$(fuzz --program "$controls/oracle.ab"); then
            echo "fuzz: a failed oracle line was not reported: $output" >&2
            exit 1
        fi
        [[ $output == *"result oracle failed"* ]] || { echo "fuzz: oracle control: $output" >&2; exit 1; }
        if output=$(fuzz --program "$controls/status.ab"); then
            echo "fuzz: a shared non-zero exit was not reported: $output" >&2
            exit 1
        fi
        [[ $output == *"exited with status 3"* ]] || { echo "fuzz: status control: $output" >&2; exit 1; }
        echo "fuzz: an oracle failure and a non-zero exit are reported through every mode"
        ;;
    build-paths)
        mkdir -p "$controls"
        # The build-file-relative paths axis (ABLA_FUZZ_BUILD_PATHS=1, tools/fuzz/build-paths.sh): a program built from four directories, the old
        # working-directory reading and four escapes agree with every mode; a planted difference between the builds is reported.
        printf 'import "abla/io"\n\n@export("run")\nfun run(): int {\n    println("c0=1")\n    0\n}\n\nfun main: int = run()\n' > "$controls/paths.ab"
        ABLA_FUZZ_BUILD_PATHS=1 fuzz --program "$controls/paths.ab"
        if output=$(ABLA_FUZZ_BUILD_PATHS=1 ABLA_FUZZ_BUILD_PATHS_PLANT=behaviour fuzz --program "$controls/paths.ab"); then
            echo "fuzz: a planted build-paths difference was not reported: $output" >&2
            exit 1
        fi
        [[ $output == *"build-paths"* ]] || { echo "fuzz: build-paths control: $output" >&2; exit 1; }
        if output=$(ABLA_FUZZ_BUILD_PATHS=1 ABLA_FUZZ_BUILD_PATHS_PLANT=bytes fuzz --program "$controls/paths.ab"); then
            echo "fuzz: a planted build-paths byte difference was not reported: $output" >&2
            exit 1
        fi
        [[ $output == *"build-paths"* ]] || { echo "fuzz: build-paths bytes control: $output" >&2; exit 1; }
        echo "fuzz: the build-paths axis agrees with the other modes and reports a planted difference in behaviour and in bytes"
        ;;
    record)
        mkdir -p "$controls"
        # The campaign record (--record, read by tools/readiness.sh as fuzz.json): both seeds counted, the run finished, its modes named.
        rm -f "$controls/fuzz.json"
        fuzz --seeds 100000-100001 --checks 12 --record "$controls/fuzz.json"
        record=$(cat "$controls/fuzz.json")
        for expected in '"campaign":"default"' '"seeds":"100000-100001"' '"agree":2' '"disagree":0' '"exitStatus":0' '"complete":true' '"modes":["fast","release","ct","ct-jit"'; do
            [[ $record == *"$expected"* ]] || { echo "fuzz: the campaign record lacks $expected: $record" >&2; exit 1; }
        done
        if fuzz --selftest --record "$controls/fuzz.json" 2>/dev/null; then echo "fuzz: --record was accepted without a seed campaign" >&2; exit 1; fi
        echo "fuzz: the campaign record counts its seeds and modes"
        ;;
    replay)
        fuzz --replay
        ;;
    control-oracle)
        # The Wasm driver builds both profiles of the combined oracle program in one step.
        # Its 120 s default timed out under Linux CI shard contention.
        # record_json_check is not here: jsonDecodeAs doubles its code with each nesting level, and that one check's release
        # module takes over three minutes to build. It belongs here again once the decoder grows with the record.
        fuzz --timeout 300 --control-oracle default_owner_check,ownership_lifetime_check,fresh_select_check,json_check,yaml_check,gzip_check,region_member_check,logical_assign_check,static_concat_check,gc_churn_check,sealed_when_check,dense_local_check,unroll_check,kernel_ops_check,call_args_check,label_jump_check,narrow_dispatch_check,sized_arith_check,text_float_check,forward_loop_check,capture_read_check,object_array_check,row_array_check,byte_array_check,long_text_check,key_sort_check
        ;;
    hosted-tasks)
        fuzz --hosted-tasks --seeds 100000 --checks 8
        ;;
    panics)
        fuzz --panics --seeds 100008 --checks 2
        ;;
    targets)
        tools/fuzz/target-steps.sh "$compiler"
        ;;
    hostless-capabilities)
        fuzz --check-hostless-capabilities
        ;;
    shared-globals)
        fuzz --shared-globals --seeds 100000
        ;;
    module-graphs)
        fuzz --module-graphs --seeds 100002
        ;;
    compile-time-tiers)
        fuzz --compile-time-tiers --seeds 100000 --checks 8
        ;;
    compile-widths)
        fuzz --compile-widths --seeds 102000-102001 --checks 3
        ;;
    strict-flat)
        fuzz --strict-flat --seeds 100000-100001
        ;;
    integer-stores)
        # A seed is one type (seed % 6: i8, u8, i16, u16, i32, u32), each in every site and value class, built three ways. With
        # a class's sites in one program a type costs about 6 CPU-seconds, so the suite takes all six.
        fuzz --integer-stores --seeds 100000-100005
        ;;
    subparser-graphs)
        fuzz --subparser-graphs --seeds 100001
        ;;
    cross-target-tiers)
        fuzz --cross-target-tiers --seeds 100001
        ;;
    subparser-refusals)
        fuzz --check-subparser-refusals
        ;;
    runtime-seals-keep)
        # Calls into the runtime's own functions from outside the stdlib are refused at their sites, their controls agree (#191);
        # ablac fmt on generated and mutated files is idempotent, whitespace only and leaves the IR unchanged. The seals seed runs
        # twice, the first time kept, so the second makes its git dependency over the first one's.
        fuzz --runtime-seals --seeds 100000 --checks 8 --keep
        ;;
    runtime-seals)
        fuzz --runtime-seals --seeds 100000 --checks 8
        ;;
    formatter)
        fuzz --formatter --seeds 100000
        # Plant a refusal at the import in the fixed original. The real
        # refusals inside the provider in both mutations must be accepted.
        mkdir -p "$controls"
        cat > "$controls/fmt-refusal" <<'SH'
#!/usr/bin/env bash
if [[ $1 == fmt && /dev/stdin -ef build/fuzz-abla/formatter-control/c0/x/provider.ab ]]; then
    echo 'error[E_FORMAT]: stdin: input has syntax errors: error[E_PARSE_EXPRESSION]: planted refusal' >&2
    echo 'source[parser]:<memory>:0:6' >&2
    exit 2
fi
exec "$FUZZ_REAL_COMPILER" "$@"
SH
        chmod +x "$controls/fmt-refusal"
        status=0
        output=$(FUZZ_REAL_COMPILER="$compiler" tools/fuzz/run --compiler "$PWD/$controls/fmt-refusal" \
            --control-formatter 2>&1) || status=$?
        [[ $status == 1 && $output == *"(1 faults of 4 cases): c0 tests/cases/chars/provider.ab"*"planted refusal"* ]] ||
            { echo "formatter refusal control: $output" >&2; exit 1; }
        # A mutation that breaks the program could be refused for an ordinary syntax error.
        # Require successful compilation, real raw spans and a formatter refusal for each valid case.
        for variant in c0 c1 c2; do
            dir=build/fuzz-abla/formatter-control/$variant
            [[ -s $dir/x.ll && -s $dir/x.spans ]] && grep -q '^error\[E_FORMAT\].*error\[E_PARSE_' "$dir/out.fmt1.err" ||
                { echo "formatter refusal control: $variant did not exercise a raw provider refusal" >&2; exit 1; }
        done
        echo "formatter: only the planted refusal outside the raw provider was reported"
        printf '%s\n' tests/cases/ct-site-errors/{action,transform}-endless.ab > "$controls/endless-list"
        echo tests/cases/compile-eval-jit/endless.ab >> "$controls/endless-list"
        fuzz --audit-formatter "$controls/endless-list"
        # Identical empty diagnostics from two timed-out compilers are not a match.
        printf 'fun main:int=1\n' > "$controls/timeout.ab"
        printf '%s\n' "$controls/timeout.ab" > "$controls/timeout-list"
        cat > "$controls/fmt-timeout" <<'SH'
#!/usr/bin/env bash
if [[ $1 == --emit-llvm && $2 == */timeout.ab ]]; then exec sleep 15; fi
exec "$FUZZ_REAL_COMPILER" "$@"
SH
        chmod +x "$controls/fmt-timeout"
        status=0
        output=$(FUZZ_REAL_COMPILER="$compiler" tools/fuzz/run --compiler "$PWD/$controls/fmt-timeout" \
            --timeout 2 --audit-formatter "$controls/timeout-list" 2>&1) || status=$?
        [[ $status == 1 && $output == *"$controls/timeout.ab"*"timed out before formatting"*"timed out after formatting"* ]] ||
            { echo "formatter timeout control: $output" >&2; exit 1; }
        ;;
    drop-differential)
        # #838: random nestings of forms around resource temporaries, each resource dropped exactly once, the log the same in all modes.
        fuzz --focus temporary_drop_check --seeds 100000 --checks 3
        ;;
    region-poison)
        # Region programs that build print what their region-free reference prints, plainly and with
        # ABLA_MEMORY_RESET_POISON=1 (which covers memoryReset). Without --baseline, refusals are only counted.
        fuzz --region-poison --seeds 100000 --checks 8
        ;;
    region-output)
        # How the region campaigns compare and report, with stub compilers.
        tools/fuzz/test-region-output.sh build/fuzz-abla/tools/fuzz
        ;;
    regex)
        fuzz --regex --seeds 100000-100001 --cases 1000
        ;;
    control-regex)
        fuzz --control-regex
        ;;
    regex-corpus)
        regex_corpus=build/fuzz-abla/regex-corpus.tsv
        zcat tests/cases/regex/corpus.tsv.gz >"$regex_corpus"
        fuzz --regex-corpus "$regex_corpus"
        ;;
    analysis-control)
        # The editor's checked scalar bodies (#1132) against full typing over seeded edits: the planted difference always, the seeds in the full form
        # (each seed is about 20 s of two editor services).
        node tools/fuzz/analysis-scalar.mjs "$compiler" --control --work build/fuzz-analysis-scalar/control
        ;;
    analysis-seeds)
        node tools/fuzz/analysis-scalar.mjs "$compiler" --seeds 1-3 --edits 16
        ;;
    *) echo "fuzz suite: no step $step" >&2; exit 2 ;;
esac
