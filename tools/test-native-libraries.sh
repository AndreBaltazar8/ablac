#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-"$project_root/build/ablac"}
[[ $compiler != */* || $compiler == /* ]] || compiler=$PWD/$compiler
output_directory="$project_root/build/native-library-test"
fixture="$project_root/tests/cases/native-library-project"
host=$(uname -s)

mkdir -p "$output_directory"
if [[ $host == Darwin ]]; then
    library="$output_directory/libabla_native_probe.dylib"
    clang -dynamiclib -install_name "$library" "$fixture/probe.c" -o "$library"
else
    library="$output_directory/libabla_native_probe.so"
    clang -shared -fPIC "$fixture/probe.c" -o "$library"
fi
LIBRARY_PATH="$output_directory${LIBRARY_PATH:+:$LIBRARY_PATH}" \
    "$compiler" build --project "$fixture" -o "$output_directory/valid" --no-cache

status=0
if [[ $host == Darwin ]]; then
    "$output_directory/valid" || status=$?
else
    LD_LIBRARY_PATH="$output_directory${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        "$output_directory/valid" || status=$?
fi
if [[ $status -ne 42 ]]; then
    printf 'manifest native-library probe returned %s, expected 42\n' \
        "$status" >&2
    exit 1
fi
if [[ $host == Darwin ]]; then
    otool -L "$output_directory/valid" | grep -F "$library" >/dev/null
else
    llvm-readelf -d "$output_directory/valid" |
        grep -F 'Shared library: [libabla_native_probe.so]' >/dev/null
fi

if "$compiler" build --project \
    "$project_root/tests/cases/native-library-invalid" \
    -o "$output_directory/invalid" \
    >"$output_directory/invalid.log" 2>&1; then
    printf '%s\n' 'invalid nativeLibraries manifest unexpectedly built' >&2
    exit 1
fi
grep -q 'error\[E_NATIVE_LIBRARY_MANIFEST\]' \
    "$output_directory/invalid.log"
# At the manifest's nativeLibraries line (4), as a place an editor reads.
grep -q '^  --> .*native-library-invalid/abla\.toml:4:1$' "$output_directory/invalid.log" ||
    { printf '%s\n' 'E_NATIVE_LIBRARY_MANIFEST has no place at abla.toml:4:1' >&2; cat "$output_directory/invalid.log" >&2; exit 1; }
# The same manifest with CR LF line ends and a blank line and a comment first: each CR LF is one line, so the place is line 6.
crlf=$output_directory/invalid-crlf
rm -rf "$crlf"; mkdir -p "$crlf"
cp "$project_root/tests/cases/native-library-invalid/main.ab" "$crlf/"
printf 'name = "native-library-invalid"\r\n\r\n# a comment\r\nversion = "0.1.0"\r\nentry = "main.ab"\r\nnativeLibraries = ["../ssl"]\r\n' > "$crlf/abla.toml"
if "$compiler" build --project "$crlf" -o "$crlf/out" > "$crlf/build.log" 2>&1; then
    printf '%s\n' 'invalid nativeLibraries manifest with CR LF unexpectedly built' >&2
    exit 1
fi
grep -q '^  --> .*invalid-crlf/abla\.toml:6:1$' "$crlf/build.log" ||
    { printf '%s\n' 'E_NATIVE_LIBRARY_MANIFEST with CR LF is not at abla.toml:6:1' >&2; cat "$crlf/build.log" >&2; exit 1; }

for invalid_project in native-library-malformed native-library-duplicate; do
    if "$compiler" build --project \
        "$project_root/tests/cases/$invalid_project" \
        -o "$output_directory/$invalid_project" \
        >"$output_directory/$invalid_project.log" 2>&1; then
        printf '%s unexpectedly built\n' "$invalid_project" >&2
        exit 1
    fi
    # A manifest the grammar of src/manifest_grammar.ab refuses (the unterminated list) never reaches the native library reader: E_PACKAGE_MANIFEST names its line.
    grep -qE 'error\[E_(NATIVE_LIBRARY|PACKAGE)_MANIFEST\]' \
        "$output_directory/$invalid_project.log"
done

printf '%s\n' \
    'manifest native libraries: linked dependency and rejected unsafe, malformed, and duplicate declarations'

# Use a private shared library with a symbol the compiler cannot supply.
(
    cd "$output_directory"
    export LIBRARY_PATH="$PWD${LIBRARY_PATH:+:$LIBRARY_PATH}"
    export LD_LIBRARY_PATH="$PWD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
    mkdir -p app/src
    cp "$fixture/abla.toml" app/
    cat >app/src/main.ab <<'AB'
import "abla/io"
import "abla/process/arguments"
noescape extern:"c" fun abla_native_probe(): i32
fun main: int {
    println("value ${int(abla_native_probe())}")
    if (processArgumentCount() == 0) return 0
    eprintln(processArgument(0))
    println(processArgument(1))
    2
}
AB
    printf 'value 42\nsecond argument\n' >want
    printf '%s\n' '--first' >want-err
    check_run() {
        local rc=0
        "$compiler" run "$@" -- --first "second argument" >out 2>err || rc=$?
        [[ $rc == 2 ]] && cmp want out && cmp want-err err || { cat out err >&2; exit 1; }
    }
    check_run --project app
    check_run --fast app/src/main.ab
    check_run --no-live --project app
    (cd app; cp ../want ../want-err .; check_run --fast)
    for mode in --live --watch --jit; do
        rc=0
        "$compiler" run "$mode" --project app >out 2>err || rc=$?
        [[ $rc == 2 && ! -s out && $(wc -l <err) == 1 ]]
        grep -F -- "$mode" err | grep -q nativeLibraries
    done
    # serve already links each generation. Check the actual program output.
    python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "$compiler" serve --project app >out 2>err &
    server=$!
    trap 'kill -TERM -- "-$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true' EXIT
    for ((attempt=0; attempt<600; ++attempt)); do
        grep -qx 'value 42' out && break
        kill -0 "$server" 2>/dev/null || break
        sleep 0.1
    done
    grep -qx 'value 42' out || { cat err >&2; exit 1; }
)
(
    cd "$output_directory"
    mkdir -p absent
    sed s/abla_native_probe/abla_missing_probe/ "$fixture/abla.toml" >absent/abla.toml
    mkdir -p absent/src
    echo 'fun main {}' >absent/src/main.ab
    if LIBRARY_PATH="$PWD${LIBRARY_PATH:+:$LIBRARY_PATH}" "$compiler" run --fast --project absent >out 2>err; then
        echo 'linked a nonexistent library' >&2
        exit 1
    fi
    grep -F 'abla_missing_probe' err | grep -Fq "$PWD" || { cat err >&2; exit 1; }
)
