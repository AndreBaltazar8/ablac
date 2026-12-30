#!/usr/bin/env bash
set -euo pipefail
# (These checks read the default cache, build/.abla-cache under the working directory.)
unset ABLA_CACHE_DIR

compiler=${1:-build/ablac.bin}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "$0")/.." && pwd)
output_directory="$project_root/build/compile-effects-test"
mkdir -p "$output_directory"
# This test rewrites the capabilities case's input.txt and abla.toml as it goes, so it works on a copy: a project directory of its own whose top-level
# directories link to the project's (tests/cases/capabilities is the exception: a copy), and it runs there (the compile-time code reads
# input.txt beside its source file, and the default cache is build/.abla-cache under the working directory). The tracked case is never
# touched, so an interrupted run leaves the tree as it was and tests that run beside this one (test-ct-bridge.sh) see the original.
work="$output_directory/work"
rm -rf -- "$work"
mkdir -p "$work/tests/cases" "$work/build"
for top in "$project_root"/*; do
    [[ ${top##*/} == build || ${top##*/} == tests ]] || ln -s "$top" "$work/${top##*/}"
done
for top in "$project_root"/tests/*; do
    [[ ${top##*/} == cases ]] || ln -s "$top" "$work/tests/${top##*/}"
done
for top in "$project_root"/tests/cases/*; do
    [[ ${top##*/} == capabilities ]] || ln -s "$top" "$work/tests/cases/${top##*/}"
done
cp -R "$project_root/tests/cases/capabilities" "$work/tests/cases/capabilities"
capabilities="$work/tests/cases/capabilities"
# Compile-time paths stay inside the source file's project; without this name the boundary would be whatever checkout holds the build directory.
printf 'name = "compile-effects-work"\n' > "$work/abla.toml"
input="$capabilities/input.txt"
manifest="$capabilities/abla.toml"
cd "$work"
network_server_pid=''
cleanup() {
    if [[ -n $network_server_pid ]]; then
        kill "$network_server_pid" 2>/dev/null || true
        wait "$network_server_pid" 2>/dev/null || true
    fi
}
trap cleanup EXIT

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-effect-filesystem.ab" \
    > "$output_directory/denied.ll" \
    2> "$output_directory/denied.err"
denied_status=$?
set -e
[[ $denied_status -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:filesystem.read:loadBuildInput->readBuildInput->ablaHostReadFile' \
    "$output_directory/denied.err"

set +e
ABLA_COMPILE_TEST_INPUT=denied \
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-effect-environment.ab" \
    > "$output_directory/environment-denied.ll" \
    2> "$output_directory/environment-denied.err"
environment_denied_status=$?
set -e
[[ $environment_denied_status -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:environment:readBuildEnvironment->compilerEnvironment' \
    "$output_directory/environment-denied.err"

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-effect-extension.ab" \
    > "$output_directory/extension-denied.ll" \
    2> "$output_directory/extension-denied.err"
extension_denied_status=$?
set -e
[[ $extension_denied_status -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:filesystem.read:measureInputs->Path.inputSize->Path.info' \
    "$output_directory/extension-denied.err"

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-effect-clock.ab" \
    > "$output_directory/clock-denied.ll" \
    2> "$output_directory/clock-denied.err"
clock_denied_status=$?
set -e
[[ $clock_denied_status -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:clock:currentBuildClock->compilerClockMilliseconds' \
    "$output_directory/clock-denied.err"

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-effect-write.ab" \
    > "$output_directory/write-denied.ll" \
    2> "$output_directory/write-denied.err"
write_denied_status=$?
set -e
[[ $write_denied_status -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:filesystem.write:compilerWriteFile' \
    "$output_directory/write-denied.err"

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-effect-network.ab" \
    > "$output_directory/network-denied.ll" \
    2> "$output_directory/network-denied.err"
network_denied_status=$?
set -e
[[ $network_denied_status -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:network:compilerTcpExchange' \
    "$output_directory/network-denied.err"

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$project_root/tests/cases/bootstrap/invalid-compile-capability-authorization.ab" \
    > "$output_directory/unauthorized.ll" \
    2> "$output_directory/unauthorized.err"
unauthorized_status=$?
set -e
[[ $unauthorized_status -ne 0 ]] || exit 1
grep -q 'compile.capability-not-authorized:filesystem.read' \
    "$output_directory/unauthorized.err"

set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$capabilities/subparser-input-denied.ab" \
    > "$output_directory/subparser-denied.ll" \
    2> "$output_directory/subparser-denied.err"
subparser_denied_status=$?
set -e
[[ $subparser_denied_status -ne 0 ]] || exit 1
grep -Eq '^(LLVM compilation|Build|compile-time evaluation) failed:' \
    "$output_directory/subparser-denied.err"
# Granted in the source but not authorized (no abla.toml beside the copy): the subparser's read is refused once at the
# call and again where the standard library's wrapper reads the path, and each refusal has a place.
mkdir -p "$output_directory/unauthorized"
cp "$capabilities/subparser-input.ab" "$output_directory/unauthorized/"
set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$compiler" --emit-llvm \
    "$output_directory/unauthorized/subparser-input.ab" \
    > /dev/null 2> "$output_directory/unauthorized.err"
set -e
denied=$(grep -c 'error\[E_COMPILE_NATIVE_DENIED\]' "$output_directory/unauthorized.err" || true)
placed=$(grep -A1 'error\[E_COMPILE_NATIVE_DENIED\]' "$output_directory/unauthorized.err" | grep -c '^source\[' || true)
[[ $denied -gt 0 && $placed == "$denied" ]] || {
    echo "compile effects: $denied refused compile-time read(s), $placed with a place" >&2
    head -12 "$output_directory/unauthorized.err" >&2
    exit 1
}

# The cache-hit checks build with --fast: an LTO build copies its cached .ll back
# over the output on a hit, which would hide the marker each check writes.
# Historical compiler identities may each have a record for this fixture.
# Remove only those recoverable input sidecars so the corruption assertion
# below targets the record published by this exact compiler invocation.
cache_directory="$work/build/.abla-cache"
if [[ -d $cache_directory ]]; then
    while IFS= read -r -d '' input_record; do
        if grep -q 'tests/cases/capabilities/input.txt' "$input_record"; then
            rm -f -- "$input_record"
        fi
    done < <(find "$cache_directory" -type f -name 'native-*.source' -print0)
fi

"$compiler" build \
    "$capabilities/entry.ab" \
    -o "$output_directory/granted" --fast
printf '%s\n' 'compile-input-cache-hit' > "$output_directory/granted.ll"
"$compiler" build \
    "$capabilities/entry.ab" \
    -o "$output_directory/granted" --fast
grep -q '^compile-input-cache-hit$' "$output_directory/granted.ll"
set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/granted"
granted_status=$?
set -e
[[ $granted_status -eq 42 ]] || exit 1

input_cache=''
while IFS= read -r -d '' input_record; do
    if grep -q 'tests/cases/capabilities/input.txt' "$input_record"; then
        input_cache=$input_record
        break
    fi
done < <(find "$work/build/.abla-cache" -type f \
    -name 'native-*.source' -print0)
[[ -n $input_cache ]] || exit 1
printf '%s\n' 'corrupt-input-record' > "$input_cache"
"$compiler" build \
    "$capabilities/entry.ab" \
    -o "$output_directory/granted" --fast
if grep -q '^compile-input-cache-hit$' "$output_directory/granted.ll"; then
    echo 'corrupt compile-input record was reused' >&2
    exit 1
fi

printf '%s\n' 'compile-input-cache-hit' > "$output_directory/granted.ll"
printf '%s\n' second > "$input"
"$compiler" build \
    "$capabilities/entry.ab" \
    -o "$output_directory/granted" --fast
if grep -q '^compile-input-cache-hit$' "$output_directory/granted.ll"; then
    echo 'compile input content change reused a stale object' >&2
    exit 1
fi
set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/granted"
changed_status=$?
set -e
[[ $changed_status -eq 7 ]] || exit 1

# Parser handlers execute before ordinary lowering, but their filesystem
# journal is still part of the final artifact identity.
printf '%s\n' first > "$input"
"$compiler" build \
    "$capabilities/subparser-input.ab" \
    -o "$output_directory/subparser-input" --fast
printf '%s\n' 'subparser-input-cache-hit' > \
    "$output_directory/subparser-input.ll"
"$compiler" build \
    "$capabilities/subparser-input.ab" \
    -o "$output_directory/subparser-input" --fast
grep -q '^subparser-input-cache-hit$' \
    "$output_directory/subparser-input.ll"
printf '%s\n' second > "$input"
"$compiler" build \
    "$capabilities/subparser-input.ab" \
    -o "$output_directory/subparser-input" --fast
if grep -q '^subparser-input-cache-hit$' \
    "$output_directory/subparser-input.ll"; then
    echo 'subparser input change reused a stale object' >&2
    exit 1
fi
set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/subparser-input"
subparser_changed_status=$?
set -e
[[ $subparser_changed_status -eq 7 ]] || exit 1

# The environment provider is deterministic: its named observation is
# journaled, cacheable while unchanged, and invalidates on value changes.
ABLA_COMPILE_TEST_INPUT=first "$compiler" build \
    "$capabilities/environment.ab" \
    -o "$output_directory/environment" --fast
printf '%s\n' 'environment-input-cache-hit' > \
    "$output_directory/environment.ll"
ABLA_COMPILE_TEST_INPUT=first "$compiler" build \
    "$capabilities/environment.ab" \
    -o "$output_directory/environment" --fast
grep -q '^environment-input-cache-hit$' \
    "$output_directory/environment.ll"
ABLA_COMPILE_TEST_INPUT=second "$compiler" build \
    "$capabilities/environment.ab" \
    -o "$output_directory/environment" --fast
if grep -q '^environment-input-cache-hit$' \
    "$output_directory/environment.ll"; then
    echo 'environment input change reused a stale object' >&2
    exit 1
fi
set +e
ABLA_COMPILE_TEST_INPUT=second \
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/environment"
environment_status=$?
set -e
[[ $environment_status -eq 7 ]] || exit 1

# Process, clock, and randomness are deliberately ambient. Even when granted,
# their presence disables native-object reuse/publication: a second build of the same source has the values of its own compile time, where a
# reused object would have the first one's. (Whether a build writes its .ll says nothing of this: a release that links a held module writes none.)
"$compiler" build "$capabilities/ambient.ab" -o "$output_directory/ambient"
ambient_effects=(
    'clock|compilerClockMilliseconds()'
    'random|compilerRandomInteger(1000000000000)'
    "process.io|compilerRunProcess([\"sh\", \"$output_directory/ambient-runs.sh\"])"
)
# (Its status is how many times it ran.)
printf '%s\n' 'runs=$(($(cat "$0.count") + 1))' 'echo "$runs" > "$0.count"' 'exit "$runs"' > "$output_directory/ambient-runs.sh"
echo 0 > "$output_directory/ambient-runs.sh.count"
for effect in "${ambient_effects[@]}"; do
    name=${effect%%|*}
    printf 'import "abla/compiler"\nimport "abla/io"\n\n#compilerGrant("%s")\n\nval ambient = #%s\n\nfun main() = println("$ambient")\n' \
        "$name" "${effect#*|}" > "$capabilities/ambient-value.ab"
    "$compiler" build "$capabilities/ambient-value.ab" -o "$output_directory/ambient-value"
    first_value=$("$output_directory/ambient-value")
    "$compiler" build "$capabilities/ambient-value.ab" -o "$output_directory/ambient-value"
    second_value=$("$output_directory/ambient-value")
    [[ $first_value =~ ^[0-9]+$ && $second_value =~ ^[0-9]+$ ]] || { echo "compile effects: $name gave no value" >&2; exit 1; }
    if [[ $first_value == "$second_value" ]]; then
        echo "ambient compile-time effects reused a native object ($name)" >&2
        exit 1
    fi
done
set +e
ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-1024} ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/ambient"
ambient_status=$?
set -e
[[ $ambient_status -eq 42 ]] || exit 1

# File outputs stay in memory until the complete compiler/toolchain succeeds.
# A failed compilation must therefore leave no externally visible output.
# (the cases write build/compile-effects-test/transaction-output.txt relative to the project, which is the work directory)
transaction_output="$work/build/compile-effects-test/transaction-output.txt"
mkdir -p "$(dirname "$transaction_output")"
rm -f -- "$transaction_output"
set +e
"$compiler" build \
    "$capabilities/write-output-failure.ab" \
    -o "$output_directory/write-output-failure" \
    > "$output_directory/write-output-failure.out" \
    2> "$output_directory/write-output-failure.err"
write_failure_status=$?
set -e
[[ $write_failure_status -ne 0 ]] || exit 1
[[ ! -e $transaction_output ]] || exit 1

"$compiler" build \
    "$capabilities/write-output.ab" \
    -o "$output_directory/write-output"
grep -q '^published-after-success$' "$transaction_output"

# A write that leaves the work copy's project (its abla.toml names it) is refused: the build fails and nothing is written.
rm -f -- "$work/../outside-project.txt"
if "$compiler" build \
    "$capabilities/write-output-invalid-path.ab" \
    -o "$output_directory/write-output-invalid-path" \
    > "$output_directory/write-output-invalid-path.log" 2>&1; then
    exit 1
fi
grep -q 'E_BUILD_PATH_OUTSIDE' "$output_directory/write-output-invalid-path.log"
[[ ! -e "$work/../outside-project.txt" ]] || exit 1

"$compiler" build \
    "$capabilities/network-bounded.ab" \
    -o "$output_directory/network-bounded"

# The listener takes a port the system picks (tests run in parallel) and
# writes it down; the case is built from a copy, beside the capabilities'
# manifest, that connects to that port instead of 39091.
network_ready="$output_directory/network-port"
network_case="$output_directory/network"
rm -rf -- "$network_ready" "$network_case"
mkdir -p "$network_case"
# The peer is an Abla program over a raw socket with literal PING/PONG bytes; the build
# below is the client (a compile-time TCP exchange), so the two share no protocol code.
"$compiler" build "$capabilities/network-peer.ab" -o "$output_directory/network-peer" --fast
cp "$manifest" "$network_case/abla.toml"
# run_network_case [wrong | changing]: serve one exchange (under a hard timeout), build the case
# against the port the peer published, and set network_live_status to the program's status.
# With `changing` the peer serves a second one, with another answer, to a second build of the same source.
run_network_case() {
    rm -f -- "$network_ready"
    timeout 60 "$output_directory/network-peer" "$network_ready" "$@" &
    network_server_pid=$!
    for _ in $(seq 1 3000); do
        [[ -e $network_ready ]] && break
        sleep 0.02
    done
    [[ -e $network_ready ]] || exit 1
    sed "s/39091/$(<"$network_ready")/" \
        "$capabilities/network-live.ab" \
        > "$network_case/network-live.ab"
    "$compiler" build \
        "$network_case/network-live.ab" \
        -o "$output_directory/network-live"
    if [[ ${1:-} == changing ]]; then
        "$output_directory/network-live" && exit 1 || [[ $? -eq 42 ]] || exit 1
        "$compiler" build "$network_case/network-live.ab" -o "$output_directory/network-live"
        # (A build that asked nothing leaves the peer waiting for its second exchange.)
        "$output_directory/network-live" || [[ $? -ne 42 ]] || kill "$network_server_pid" 2>/dev/null || true
    fi
    wait "$network_server_pid" || true
    network_server_pid=''
    set +e
    "$project_root/tools/run-limited.sh" "$output_directory/network-live"
    network_live_status=$?
    set -e
}
# Control: a peer that answers NOPE must make the program fail.
run_network_case wrong
[[ $network_live_status -ne 42 ]] || { echo 'compile effects: the network case passed against a wrong peer' >&2; exit 1; }
run_network_case
[[ $network_live_status -eq 42 ]] || exit 1
run_network_case changing
[[ $network_live_status -eq 1 ]] || { echo 'network compile-time effect reused a native object' >&2; exit 1; }

printf '%s\n' 'compileCapabilities = []' > "$manifest"
set +e
"$compiler" build \
    "$capabilities/entry.ab" \
    -o "$output_directory/granted" --fast \
    > "$output_directory/manifest-denied.out" \
    2> "$output_directory/manifest-denied.err"
manifest_status=$?
set -e
[[ $manifest_status -ne 0 ]] || exit 1
grep -q 'compile.capability-not-authorized:filesystem.read' \
    "$output_directory/manifest-denied.err"

printf '%s\n' 'compile effects: denial + full-mask authorization + deterministic input invalidation + ambient non-cacheability passed'
