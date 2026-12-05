#!/usr/bin/env bash
# A top-level `#` action goes through the pre-semantic stages (src/pipeline_actions.ab): it can call a generic function or extension,
# an overloaded function, and pass an array literal that takes its type from the parameter. Each fixture builds, and runs to 42.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
if [[ $compiler != /* ]]; then compiler=$root/$compiler; fi
out=build/action-pipeline-test
mkdir -p "$out"
for name in generic overload extension imported name-clash; do
    "$compiler" build "tests/cases/action-pipeline/$name.ab" -o "$out/$name" --fast --no-cache
    status=0
    "$out/$name" > "$out/$name.log" 2>&1 || status=$?
    [[ $status == 42 ]] || { cat "$out/$name.log" >&2; echo "action-pipeline $name: exit $status, not 42" >&2; exit 1; }
done
echo 'action pipeline: an action calls a generic, an overload, a generic extension and an imported private generic'
