#!/usr/bin/env bash
# Test programs that share a large library are built as one: a file that imports each of them as a name and runs the one an
# environment variable names, so the library is compiled once and every case still has a process of its own.
# case_launchers VARIABLE GROUP.ab PROGRAM DIRECTORY: writes DIRECTORY/NAME for each `import "….ab" as …` of GROUP.ab, a script
# that becomes PROGRAM (an absolute path) with VARIABLE=NAME. A tool that reads or emulates the program needs PROGRAM itself.
case_launchers() {
    local name count=0
    for name in $(sed -n 's/^import "\(.*\/\)\{0,1\}\([^/]*\)\.ab" as .*/\2/p' "$2"); do
        printf '#!/bin/sh\n%s=%s exec "%s" "$@"\n' "$1" "$name" "$3" > "$4/$name"
        chmod +x "$4/$name"
        count=$((count + 1))
    done
    ((count > 0)) || { echo "case launchers: $2 imports no case" >&2; return 1; }
}
