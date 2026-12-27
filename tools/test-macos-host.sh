#!/usr/bin/env bash
set -euo pipefail

if [[ $(uname -s) != Darwin ]]; then
    printf '%s\n' 'macOS host test requires a Darwin host' >&2
    exit 2
fi

case "$(uname -m)" in
    x86_64) expected_architecture=x86_64 ;;
    arm64) expected_architecture=arm64 ;;
    *)
        printf 'unsupported macOS test architecture: %s\n' "$(uname -m)" >&2
        exit 2
        ;;
esac

compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/macos-host-test"
mkdir -p "$output_directory"

# Run before compiler-dependent checks so limiter failures are reported directly.
bash "$project_root/tests/cases/run-limited/darwin-parent-death.sh" \
    "$project_root/tools/run-limited.sh"
"$project_root/tools/test-run-limited.sh"

expect_status_42() {
    set +e
    "$@"
    local status=$?
    set -e
    if [[ $status -ne 42 ]]; then
        printf 'macOS host test: expected status 42, got %s: %s\n' \
            "$status" "$*" >&2
        exit 1
    fi
}

"$compiler" build "$project_root/tests/cases/bootstrap/block.ab" \
    --fast -o "$output_directory/block"
file "$output_directory/block" |
    grep "Mach-O 64-bit executable $expected_architecture" >/dev/null
expect_status_42 "$output_directory/block"

"$compiler" build "$project_root/tests/cases/modules/portable-io.ab" \
    --fast -o "$output_directory/portable-io"
set +e
"$output_directory/portable-io" > "$output_directory/portable-io.txt"
io_status=$?
set -e
[[ $io_status -eq 42 ]] || exit 1
printf 'Hello, world!\nportable io\n' > "$output_directory/portable-io.expected"
cmp "$output_directory/portable-io.expected" \
    "$output_directory/portable-io.txt"

"$compiler" build "$project_root/tests/cases/io/stdin.ab" --fast -o "$output_directory/stdin"
printf abcde | "$output_directory/stdin" > "$output_directory/stdin.txt"
printf 'stdin.limit:-1stdin.tooLarge:3ok:1:eok:0:' | cmp - "$output_directory/stdin.txt"

"$compiler" build "$project_root/tests/cases/unix-stream/main.ab" \
    --fast -o "$output_directory/unix-stream"
expect_status_42 "$output_directory/unix-stream"

# RSA keys load and sign with the target's own random source (a guard on x86-64 alone failed every private operation here).
"$compiler" build "$project_root/tests/cases/rsa-default-random/main.ab" \
    --fast -o "$output_directory/rsa-default-random"
expect_status_42 "$output_directory/rsa-default-random"

# Includes IPv4/IPv6, Unix, event and TLS request peer metadata.
"$project_root/tools/test-http-peer.sh" "$compiler"

"$compiler" build "$project_root/tests/cases/uuid/main.ab" \
    --fast -o "$output_directory/uuid"
expect_status_42 "$output_directory/uuid"

# --coverage-functions by the BSD system calls (before the TLS steps, so its evidence survives their failures).
"$project_root/tools/test-coverage-macos.sh" "$compiler"
"$project_root/tools/test-device-serial.sh" "$compiler"
"$project_root/tools/test-path-file-mode.sh" "$compiler"
"$project_root/tools/test-proc-self-exe.sh" "$compiler"
# Exercise the Darwin openat/no-follow and descriptor-relative filesystem shims.
"$project_root/tools/test-open-nofollow.sh" "$compiler"
"$project_root/tools/test-secure-fs.sh" "$compiler"
"$project_root/tools/test-fs-watch.sh" "$compiler"
"$project_root/tools/test-fs-walk.sh" "$compiler"
"$project_root/tools/test-io-terminal.sh" "$compiler"
"$project_root/tools/test-xtensa-companion-offline.sh" "$compiler"
"$project_root/tools/test-xtensa-catalog.sh" "$compiler"
"$project_root/tools/test-compiler-capture-process.sh" "$compiler"
"$project_root/tools/test-package-git-timeout.sh" "$compiler"
"$project_root/tools/test-package-case-fold.sh" "$compiler"
"$project_root/tools/test-package-cache-integrity.sh" "$compiler"
"$project_root/tools/test-xtensa-native.sh" "$compiler"
"$project_root/tools/test-xtensa-http-stream.sh" "$compiler"
"$project_root/tools/test-tls-unix.sh" "$compiler"

"$compiler" build "$project_root/tests/cases/modules/filesystem.ab" \
    --fast -o "$output_directory/filesystem"
expect_status_42 "$output_directory/filesystem"

# The compiler uses the virtual image link to find its installed toolchain.
"$compiler" build "$project_root/tests/cases/xtensa-routing/image-path.ab" \
    --fast -o "$output_directory/image-path"
expect_status_42 "$output_directory/image-path"

"$compiler" build "$project_root/tests/cases/path-home/main.ab" \
    --fast -o "$output_directory/path-home"
HOME='/tmp/abla test home' ABLA_EXPECT_HOME='/tmp/abla test home' "$output_directory/path-home"
env -u HOME ABLA_EXPECT_HOME='<none>' "$output_directory/path-home"
HOME='' ABLA_EXPECT_HOME='<none>' "$output_directory/path-home"

"$compiler" build "$project_root/tests/cases/process-pipeline/main.ab" \
    --fast -o "$output_directory/pipeline"
"$output_directory/pipeline"
# A pipeline's children get SIGPIPE's default action back although this shell ignores it.
(trap '' PIPE; "$output_directory/pipeline")
"$compiler" build "$project_root/tests/cases/process-pipeline/groups.ab" \
    --fast -o "$output_directory/pipeline-groups"
ABLA_GROUP_TEST_FILE="$output_directory/pipeline-group.txt" "$output_directory/pipeline-groups"

"$compiler" build "$project_root/tests/cases/modules/process-capture.ab" \
    --fast -o "$output_directory/process-capture"
expect_status_42 "$output_directory/process-capture"
"$compiler" build "$project_root/tests/cases/windows/capture-within.ab" --fast -o "$output_directory/both"
expect_status_42 "$output_directory/both"
"$compiler" build "$project_root/tests/cases/process-capture-within/main.ab" --fast -o "$output_directory/within"
(
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cd "$work"
    mkfifo blocked
    printf abc >source
    "$output_directory/within"
    test ! -e started
)

expect_status_42 \
    "$compiler" run --jit "$project_root/tests/cases/bootstrap/block.ab"

"$project_root/tools/test-codegen-cache-race.sh" "$compiler"

# Reporting only (never fails): linker, thread-register and kernel facts for #811(b); read the "probe:" lines of the log.
"$project_root/tools/probe-macos-linker.sh" || true

printf '%s\n' \
    'macOS host: Mach-O build, console, filesystem, process, and ORC paths passed'
