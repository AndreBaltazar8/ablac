#!/usr/bin/env bash
# The scheduled fuzz run (.github/workflows/fuzz-nightly.yml): one fuzzer, for a bounded time, on seeds that differ from run to run.
#   tools/fuzz/nightly.sh FUZZER COMPILER SECONDS OUTDIR [FIRST-SEED]
# FUZZER is one of:
#   region          tools/region-fuzz/fuzz.mjs, 20 programs a seed, with tools/region-fuzz/known-holes.txt
#   region-shapes   one shape per program, every fourth seed 32 paired read/store transformations
#   drop            tools/fuzz/drop-differential (resource drops, six modes; a disagreement is minimised to one check)
#                   after one seed each of sealed wrapper loops and noescape callbacks in the same six modes
#   source          tools/source-fuzz/fuzz.mjs (mutated repository sources), 40 mutants a seed; an odd seed mutates the tests of the newer
#                   syntax (character literals, enums, destructuring, the indexed for, downTo and step, Result, sealed `when`) with the
#                   tokens of that syntax added to the pool (FUZZ_SYNTAX=1), an even one the whole of tests/cases as before
#   analysis        tools/analysis-fuzz/fuzz.mjs (hostile requests to `ablac analyze --stdio`), 10 sessions a seed
# Seeds start at FIRST-SEED (default: the day's number times 1000, so each day's run is new and can be repeated) and go up
# one a batch until SECONDS would be passed. Each batch works in OUTDIR/work. A finding (the fuzzer's exit status 1) copies
# what reproduces it into OUTDIR/findings/<fuzzer>-<seed>/ (the fuzzer's findings.txt, its kept program or script, and for
# drop the minimised program) with REPRODUCE, the command that repeats it, and the run goes on to the next seed. OUTDIR/summary.txt
# lists every seed and its result. The exit status is 1 when anything was found, 2 for a fuzzer that could not run (the run stops
# there), else 0.
# Nothing is fetched: the fuzzers build local sources with a private HOME and package cache.
set -euo pipefail
fuzzer=${1:?usage: nightly.sh FUZZER COMPILER SECONDS OUTDIR [FIRST-SEED]}
compiler=${2:?compiler}
budget=${3:?seconds}
out=${4:?outdir}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
[[ $compiler == /* ]] || compiler=$PWD/$compiler
[[ $out == /* ]] || out=$PWD/$out
[[ $budget =~ ^[0-9]+$ ]] || { echo "fuzz nightly: SECONDS must be a whole number: $budget" >&2; exit 2; }
first=${5:-$(( $(date -u +%s) / 86400 * 1000 ))}
[[ $first =~ ^[0-9]+$ ]] || { echo "fuzz nightly: FIRST-SEED must be a whole number: $first" >&2; exit 2; }
# The drop fuzzer's own work folder (tools/fuzz/main.ab's FUZZ_WORK): its minimised programs are copied out of it, never uploaded from it.
drop_work=$root/build/fuzz-abla
known_nopos=E_NO_MAIN,E_BUILD_COMMAND_UNSUPPORTED
# The tests of the newer syntax, for the source fuzzer's odd seeds: directories and single files of tests/cases.
syntax_corpus=tests/cases/chars,tests/cases/enums,tests/cases/destructuring,tests/cases/for-index,tests/cases/result,tests/cases/sealed-when,tests/cases/modules/char-literals.ab,tests/cases/modules/enums.ab,tests/cases/modules/destructuring.ab,tests/cases/modules/for-index.ab,tests/cases/modules/for-index-unroll.ab,tests/cases/modules/for-range.ab,tests/cases/modules/for-range-extremes.ab,tests/cases/modules/for-range-forms.ab,tests/cases/modules/result.ab,tests/cases/formatter/characters.input.ab,tests/cases/formatter/destructuring.input.ab,tests/cases/formatter/enums.input.ab,tests/cases/formatter/for-index.input.ab
case $fuzzer in
    region|region-shapes|drop|source|analysis) ;;
    *) echo "fuzz nightly: unknown fuzzer '$fuzzer' (region, region-shapes, drop, source, analysis)" >&2; exit 2 ;;
esac
command -v node > /dev/null || { echo 'fuzz nightly: node is needed' >&2; exit 2; }
"$compiler" --version > /dev/null 2>&1 || { echo "fuzz nightly: the compiler does not run: $compiler" >&2; exit 2; }
mkdir -p "$out/work" "$out/findings"
summary=$out/summary.txt
: > "$summary"
export ABLA_SYSROOT=$root ABLA_DEBUG=0
start=$(date +%s)
found=0
broken=0
seed=$first
# The longest a batch is allowed (the per-program limit times the batch, roughly); a batch is started only when it fits.
case $fuzzer in
    region|region-shapes) batch_limit=1300 ;;
    drop) batch_limit=600 ;;
    source) batch_limit=600 ;;
    analysis) batch_limit=600 ;;
esac
while :; do
    now=$(date +%s)
    left=$((budget - (now - start)))
    # Stop when not even a short batch fits; a batch that runs long is cut at what is left (its seed then counts as cut, not found).
    ((left >= 60)) || break
    limit=$((left < batch_limit ? left : batch_limit))
    work=$out/work/$seed
    rm -rf "$work"; mkdir -p "$work"
    status=0
    case $fuzzer in
        region|region-shapes)
            shapes=0; [[ $fuzzer == region-shapes ]] && shapes=1
            pairs=0; count=20
            if ((shapes && seed % 4 == 0)); then
                pairs=1; shapes=0; count=32
            fi
            reproduce="FUZZ_PAIRS=$pairs FUZZ_ONLY_SHAPES=$shapes FUZZ_KNOWN=tools/region-fuzz/known-holes.txt node tools/region-fuzz/fuzz.mjs COMPILER $seed $count OUT 60"
            (cd "$root" && FUZZ_PAIRS=$pairs FUZZ_ONLY_SHAPES=$shapes FUZZ_KNOWN=$root/tools/region-fuzz/known-holes.txt \
                timeout -k 10 "$limit" node tools/region-fuzz/fuzz.mjs "$compiler" "$seed" "$count" "$work" 60) > "$work/log.txt" 2>&1 || status=$?
            ;;
        source)
            # FUZZ_ADD_MAIN: a mutant that lost its `fun main` gets one, so it is checked whole. FUZZ_KNOWN_NOPOS: E_NO_MAIN (a mutant that
            # broke `fun main` itself) and E_BUILD_COMMAND_UNSUPPORTED (a build node, which --emit-llvm does not run) have no position by design.
            corpus=tests/cases; syntax=0
            if ((seed % 2 == 1)); then corpus=$syntax_corpus; syntax=1; fi
            reproduce="FUZZ_ADD_MAIN=1 FUZZ_KNOWN_NOPOS=$known_nopos FUZZ_CORPUS=$corpus FUZZ_SYNTAX=$syntax node tools/source-fuzz/fuzz.mjs COMPILER $seed 40 OUT 30 8"
            (cd "$root" && FUZZ_ADD_MAIN=1 FUZZ_KNOWN_NOPOS=$known_nopos FUZZ_CORPUS=$corpus FUZZ_SYNTAX=$syntax timeout -k 10 "$limit" node tools/source-fuzz/fuzz.mjs "$compiler" "$seed" 40 "$work" 30 8) > "$work/log.txt" 2>&1 || status=$?
            ;;
        analysis)
            reproduce="node tools/analysis-fuzz/fuzz.mjs COMPILER $seed 10 OUT 60 8"
            (cd "$root" && timeout -k 10 "$limit" node tools/analysis-fuzz/fuzz.mjs "$compiler" "$seed" 10 "$work" 60 8) > "$work/log.txt" 2>&1 || status=$?
            ;;
        drop)
            # Run both families within this lane's budget, sharing the minimiser and finding handling.
            # Then continue with five seeds of the drop campaign per batch.
            case $((seed - first)) in
                0) campaign=(tools/fuzz/run --focus forward_loop_check --seeds "$seed") ;;
                1) campaign=(tools/fuzz/run --focus capture_read_check --seeds "$seed") ;;
                *) campaign=(tools/fuzz/drop-differential --seeds "$((seed * 5))-$((seed * 5 + 4))") ;;
            esac
            reproduce="${campaign[*]} --compiler COMPILER"
            mkdir -p "$drop_work"
            before=$(find "$drop_work" -maxdepth 1 -name 'min*' -type d | sort)
            (cd "$root" && timeout -k 10 "$limit" "${campaign[@]}" --compiler "$compiler") > "$work/log.txt" 2>&1 || status=$?
            # The minimised programs this batch kept.
            while IFS= read -r kept; do
                if [[ -n $kept && -f $kept/program.ab ]]; then
                    mkdir -p "$work/minimised/$(basename "$kept")"
                    cp "$kept/program.ab" "$work/minimised/$(basename "$kept")/" || true
                fi
            done < <(comm -13 <(printf '%s\n' "$before") <(find "$drop_work" -maxdepth 1 -name 'min*' -type d | sort))
            ;;
    esac
    # A finding is what the fuzzer wrote down, not its exit status alone: node exits 1 for an uncaught exception too. The region,
    # source and analysis fuzzers write findings.txt; drop prints a `seed N: ...` report line that is not an agreement. A batch cut
    # at the time limit keeps what it found before the cut.
    finding=0
    if [[ $fuzzer == drop ]]; then
        if awk '/^seed [0-9]+: / && !/ checks agree in / { f = 1 } END { exit !f }' "$work/log.txt"; then finding=1; fi
    elif [[ -s $work/findings.txt ]]; then
        finding=1
    fi
    cut=0
    ((status == 124 || status == 137)) && cut=1
    if ((finding && (status == 1 || cut))); then
        found=1
        keep=$out/findings/$fuzzer-$seed
        mkdir -p "$keep"
        # What reproduces it: the fuzzer's findings and kept files, never its whole work folder (a program a batch only passed through is not kept).
        for file in "$work"/findings.txt "$work"/hole-*.ab "$work"/*.jsonl "$work"/log.txt; do
            if [[ -f $file ]]; then cp "$file" "$keep/"; fi
        done
        if [[ -f $work/findings.txt ]]; then
            while IFS= read -r kept; do
                if [[ -f $kept && $kept == "$work"/* ]]; then cp "$kept" "$keep/"; fi
            done < <(grep -o 'kept [^ ]*' "$work/findings.txt" | sed 's/^kept //' || true)
        fi
        if [[ -d $work/minimised ]]; then cp -r "$work/minimised" "$keep/"; fi
        printf 'From the repository root at the commit this run built, with COMPILER that build and OUT an empty folder:\n  %s\n' "$reproduce" > "$keep/REPRODUCE"
        if ((cut)); then echo "$seed FOUND, then cut at the time limit (findings/$fuzzer-$seed)" >> "$summary"
        else echo "$seed FOUND (findings/$fuzzer-$seed)" >> "$summary"; fi
    elif ((cut)); then
        echo "$seed cut at the time limit" >> "$summary"
    elif ((status == 0)); then
        echo "$seed clean" >> "$summary"
    else
        # Any other status, or 1 with nothing written down (a crash of the fuzzer itself).
        broken=1
        echo "$seed did not run (status $status): $(tail -n 3 "$work/log.txt" | tr '\n' ' ' | cut -c1-300)" >> "$summary"
        # A fuzzer that cannot run does not mend on the next seed: stop rather than spend the budget on the same failure.
        break
    fi
    seed=$((seed + 1))
done
runs=$(wc -l < "$summary")
echo "fuzz nightly: $fuzzer, $runs batch(es) from seed $first in $(( $(date +%s) - start )) s: $(grep -c FOUND "$summary" || true) with findings, $(grep -c 'did not run' "$summary" || true) that did not run"
cat "$summary"
if ((found)); then exit 1; fi
if ((broken)); then exit 2; fi
((runs > 0)) || { echo 'fuzz nightly: no batch fitted in the time given' >&2; exit 2; }
exit 0
