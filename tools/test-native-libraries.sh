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
for attempt in 1 2; do
    status=0
    "$compiler" check --project "$project_root/tests/cases/native-library-invalid" >"$output_directory/check.log" 2>&1 || status=$?
    [[ $status == 1 ]] || { echo "invalid nativeLibraries check $attempt returned $status" >&2; exit 1; }
    grep -F "error[E_NATIVE_LIBRARY_MANIFEST]" "$output_directory/check.log"
    grep -q "^  --> .*native-library-invalid/abla\.toml:4:1$" "$output_directory/check.log"
done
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
        grep -F -- "$mode" err | grep nativeLibraries > /dev/null
    done
    # serve already links each generation. Check the actual program output.
    # (In a process group of its own, so that the end stops its programs too.)
    set -m
    "$compiler" serve --project app >out 2>err &
    server=$!
    set +m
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
    grep -F "absent/abla.toml:4:1" err
    grep -F 'abla_missing_probe' err | grep -F "$PWD" > /dev/null || { cat err >&2; exit 1; }
    if [[ $host == Linux ]]; then
        grep -Fq 'unable to find library -labla_missing_probe' err
        head -1 err | grep -F '`abla.toml` names `abla_missing_probe`, but the linker' >/dev/null || { cat err >&2; exit 1; }
        grep -Fq 'Install the development library or set LIBRARY_PATH to the directory containing `libabla_missing_probe.so` or `libabla_missing_probe.a`.' err
        # The library exists. An unresolved extern must not suggest installing it.
        cp "$fixture/abla.toml" absent/abla.toml
        sed s/abla_native_probe/abla_unknown_symbol/g "$fixture/src/main.ab" >absent/src/main.ab
        if LIBRARY_PATH="$PWD${LIBRARY_PATH:+:$LIBRARY_PATH}" "$compiler" run --fast --project absent >out 2>err; then
            echo 'linked a nonexistent function' >&2
            exit 1
        fi
        grep -Fq 'undefined symbol: abla_unknown_symbol' err
        if grep -Fq 'Install the development library' err; then cat err >&2; exit 1; fi
    fi
)

# A balanced run with a native dependency links the emitted units into a
# host executable. Force the HTTP graph to remain reachable without binding.
if [[ $host == Linux && $(uname -m) == x86_64 ]] &&
    (( $(nproc) >= 3 )) && awk '/^MemAvailable:/ {ok = $2 >= 262144} END {exit !ok}' /proc/meminfo; then
    (
        cd "$output_directory"
        export LIBRARY_PATH="$PWD${LIBRARY_PATH:+:$LIBRARY_PATH}"
        export LD_LIBRARY_PATH="$PWD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
        unset ABLA_CODEGEN_UNITS ABLA_CODEGEN_UNITS_MINIMUM ABLA_NATIVE_JOBS
        export ABLA_CODEGEN_UNITS_TRACE=1
        mkdir -p linked/src
        cp "$fixture/abla.toml" linked/
        {
            echo 'import "abla/process/arguments"'
            echo 'import "abla/io"'
            sed 's/fun main: int/fun serve: int/' "$project_root/examples/event-http-server.ab"
            cat <<'AB'
noescape extern:"c" fun abla_native_probe(): i32
fun main: int {
    if (processArgumentCount() == 999) return serve()
    println("value ${int(abla_native_probe())} ${processArgument(0)}")
    0
}
AB
        } >linked/src/main.ab
        linked_run() {
            ABLA_CODEGEN_JOBS=$1 "$compiler" run --cache-dir "$cache" --project linked -- demo >out 2>err ||
                { cat err >&2; exit 1; }
            grep -Fxq "$2 42 demo" out || { cat out err >&2; exit 1; }
        }
        cache=$(mktemp -d "$PWD/link-cache.XXXXXX")
        trap 'rm -rf "$cache"' EXIT
        linked_run 1 value
        if grep -Fq '(native-elf-o1)' err; then echo 'split a serial host link' >&2; exit 1; fi
        linked_run 2 value
        grep -Fq '2 at once (native-elf-o1)' err || { cat err >&2; exit 1; }
        linked_run 4 value
        sed 's/println("value /println("edited /' linked/src/main.ab >edited
        mv edited linked/src/main.ab
        linked_run 4 edited
        grep -Fq '(native-elf-o1)' err || { cat err >&2; exit 1; }
    )
fi

# The Windows cross-link has no user import libraries. The same manifest
# must work when the Windows entry never calls the declared library.
if [[ $host == Linux ]]; then
    (
        export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
        mkdir -p "$output_directory/windows"
        cd "$output_directory/windows"
        cp "$fixture/abla.toml" .
        mkdir -p src
        build_windows() {
            "$compiler" build --project . --fast --target x86_64-windows --no-cache -o demo.exe >out 2>err
        }
        echo 'fun main: int = 0' >src/main.ab
        build_windows && [[ -s demo.exe && ! -s err ]] || { cat err >&2; exit 1; }
        cp "$fixture/src/main.ab" src/main.ab
        if build_windows; then echo 'linked an unresolved symbol' >&2; exit 1; fi
        awk '
            /undefined symbol: abla_native_probe/ { unresolved = NR }
            /error\[E_BUILD_TARGET_CAPABILITY\]: Abla does not link nativeLibraries \(abla_native_probe\) for Windows yet\. Build for Linux or macOS\./ { advice = NR }
            /^  --> .*abla\.toml:4:1$/ { place = NR }
            END { exit !(unresolved && advice > unresolved && place == advice + 1) }
        ' err || { cat err >&2; exit 1; }
        # A linker error unrelated to missing symbols must stand alone.
        mkdir -p bin
        printf '#!/bin/sh\necho "lld-link: error: cannot open demo.exe" >&2\nexit 1\n' >bin/lld-link
        chmod +x bin/lld-link
        if PATH="$PWD/bin:$PATH" ABLA_LINK_INPROCESS=0 build_windows; then exit 1; fi
        grep -q 'cannot open demo.exe' err && ! grep -q E_BUILD_TARGET_CAPABILITY err || { cat err >&2; exit 1; }
        sed -i '/^nativeLibraries/d' abla.toml
        if build_windows; then exit 1; fi
        grep -q 'undefined symbol: abla_native_probe' err && ! grep -q E_BUILD_TARGET_CAPABILITY err || { cat err >&2; exit 1; }
        echo 'Windows native libraries: only a missing symbol with declared libraries explains the manifest'
    )
fi
