#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
package="$project_root/tests/cases/package-project"
output="$package/build/package-probe"

"$compiler" build --project "$package" --fast
set +e
"$project_root/tools/run-limited.sh" "$output"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

set +e
"$compiler" run --project "$package"
run_status=$?
set -e
[[ $run_status -eq 42 ]] || exit 1

for cmd in 'build --fast' check run; do
    status=0
    invalid_output=$("$compiler" $cmd --project "$project_root/tests/cases/package-project-invalid" 2>&1) || status=$?
    [[ $status == 1 && $invalid_output == *'package entry must be a safe relative path'* ]] || exit 1
done

printf '%s\n' 'package workflow: TOML build/run + unsafe-path rejection passed'
