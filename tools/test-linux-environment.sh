#!/usr/bin/env bash
# linuxEnvironment (abla/sys/linux/process) finds a variable by its exact name, in a fixed environment
# (tests/cases/linux-environment/main.ab): a name that is a prefix of another or extends one, an empty value, `=` in a
# value, the last entry, and absent names.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/linux-environment-test
mkdir -p "$out"
"$compiler" build tests/cases/linux-environment/main.ab -o "$out/main" --fast --no-cache
# (ABLA_ENV_AB before ABLA_ENV_A: the longer name comes first, so a prefix match would take it.)
env -i ABLA_ENV_AB=two ABLA_ENV_A=one ABLA_ENV_EMPTY= ABLA_ENV_EQUALS=a=b= ABLA_ENV_LAST=end "$out/main"
echo 'linuxEnvironment: exact names, empty and =-holding values, absent names'
