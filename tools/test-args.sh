#!/usr/bin/env bash
# abla/args on a real command line: tests/cases/args/tool.ab reads its process arguments and prints what it parsed, the help (against
# tests/cases/args/help.expected), or the one-line error with the usage line and exit status 2. The same parser's behaviour on argument
# arrays is tests/cases/modules/args.ab (with interp/jit/auto rows in tests/cases/parity/expected-pass.txt).
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/args"
mkdir -p "$output_directory"
"$compiler" build "$project_root/tests/cases/args/tool.ab" -o "$output_directory/tool" --no-cache > "$output_directory/build.log" 2>&1 ||
    { cat "$output_directory/build.log" >&2; exit 1; }

usage='usage: tool [options] <model> [ids]'
check() { # expected-status expected-output args...
    local want_status=$1 want_output=$2 got status
    shift 2
    set +e
    got=$("$output_directory/tool" "$@" 2>&1)
    status=$?
    set -e
    [[ $status -eq $want_status && $got == "$want_output" ]] || {
        echo "args: tool $* gave status $status and:" >&2
        echo "$got" >&2
        echo "wanted status $want_status and:" >&2
        echo "$want_output" >&2
        exit 1
    }
}

check 0 "$(cat "$project_root/tests/cases/args/help.expected")" --help
check 0 "$(cat "$project_root/tests/cases/args/help.expected")" m -h
check 0 "$(cat "$project_root/tests/cases/args/help.expected")" --bogus --help
check 0 "$(cat "$project_root/tests/cases/args/help.expected")" --out -- --help
check 0 "$(cat "$project_root/tests/cases/args/help.expected")" --ctx -- -h
check 0 "$(cat "$project_root/tests/cases/args/help.expected")" -o -h
check 0 'out=-- chunk=512 ctx=0 quiet=false fuse=false/false files=-h' -o -- -- -h
check 0 'out=--ctx chunk=512 ctx=0 quiet=false fuse=false/false files=-h' --out --ctx -- -h
check 0 'out=abc chunk=512 ctx=0 quiet=false fuse=false/false files=--help' --out=abc -- --help
check 0 'out= chunk=512 ctx=0 quiet=false fuse=false/false files=m' m
check 0 'out= chunk=512 ctx=0 quiet=false fuse=false/false files=duas 🍵,' 'duas 🍵' ''
check 0 'out=x chunk=8 ctx=-1 quiet=true fuse=true/true files=m,ids' -o x --chunk=8 --ctx -1 -q --fuse m ids
check 0 'out=y chunk=512 ctx=0 quiet=false fuse=false/true files=m' --out=y --no-fuse m
check 0 'out= chunk=512 ctx=0 quiet=false fuse=false/false files=-q' -- -q
check 2 "tool: unknown option --chnk (did you mean --chunk?)
$usage" --chnk 3 m
check 2 "tool: --ctx needs a value (N)
$usage" m --ctx
check 2 "tool: --chunk needs a number, got \"x\"
$usage" m --chunk x
check 2 "tool: --chunk: 99999999999999999999 does not fit a whole number
$usage" m --chunk=99999999999999999999
check 2 "tool: unexpected argument \"c\"
$usage" a b c
check 2 "tool: expected at least 1 argument (<model> [ids]), got 0
$usage"
check 2 "tool: --quiet takes no value
$usage" --quiet=1 m
echo "args: help, values, defaults, toggles, -- and 7 refused command lines match"
