#!/usr/bin/env bash
# Run with the compiler payload inside the Linux development shell. Force the
# external tools even for hello, which can otherwise stay wholly in process.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Linux ]] && getconf GNU_LIBC_VERSION >/dev/null 2>&1 ||
    { echo "LLVM child environment requires glibc Linux"; exit 0; }
compiler=${1:-build/ablac.bin}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ABLA_SYSROOT=$PWD ABLA_KEEP_LLVM_TEXT=1 ABLA_CODEGEN_INPROCESS=0
REAL_OPT=$(command -v opt)
REAL_LLC=$(command -v llc)
export REAL_OPT REAL_LLC
export SENTINEL='other=value with spaces' EMPTY='' RECORD=$work
# An ELF executable with the host's actual interpreter. Observe the environment
# before any shell can change it, then run the real tool with the same argv.
cat >"$work/probe.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
    const char *name = strrchr(argv[0], '/');
    name = name ? name + 1 : argv[0];
    const char *value = getenv("GLIBC_TUNABLES");
    char path[4096];
    snprintf(path, sizeof path, "%s/%s.env", getenv("RECORD"), name);
    FILE *log = fopen(path, "a");
    if (!log || !getenv("SENTINEL") || strcmp(getenv("SENTINEL"), "other=value with spaces")
        || !getenv("EMPTY") || *getenv("EMPTY")) return 90;
    fprintf(log, "%s\n", value ? value : "<unset>");
    if (fclose(log)) return 91;
    execv(getenv(!strcmp(name, "opt") ? "REAL_OPT" : "REAL_LLC"), argv);
    return 92;
}
C
cc "$work/probe.c" -o "$work/opt"
ln -s opt "$work/llc"
check() {
    local label=$1 expected=$2 tool
    rm -f "$work/"*.env
    "$compiler" build tests/cases/tour/01-hello.ab --offline --no-cache -o "$work/hello"
    for tool in opt llc; do
        printf '%s\n' "$expected" | diff -u - "$work/$tool.env" ||
            { echo "$label failed for $tool" >&2; exit 1; }
    done
    if [[ -f $work/reference ]]; then cmp "$work/reference" "$work/hello"
    else cp "$work/hello" "$work/reference"; fi
}
unset GLIBC_TUNABLES
export ABLA_LLVM_TOOLS=$work
check configured glibc.malloc.hugetlb=1
GLIBC_TUNABLES=glibc.malloc.trim_threshold=65536 check existing glibc.malloc.trim_threshold=65536
GLIBC_TUNABLES='' check empty ''
unset ABLA_LLVM_TOOLS
PATH=$work:$PATH check path '<unset>'
# An explicitly configured shell wrapper has no known ELF interpreter.
mkdir "$work/scripts"
for tool in opt llc; do
    printf '#!/bin/sh\nexec "%s/%s" "$@"\n' "$work" "$tool" >"$work/scripts/$tool"
    chmod +x "$work/scripts/$tool"
done
ABLA_LLVM_TOOLS=$work/scripts check script '<unset>'
echo 'opt and llc received the expected environment and hello matched'
