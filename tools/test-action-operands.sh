#!/usr/bin/env bash
# A trailing operator makes two top-level actions into one expression.
set -euo pipefail
compiler=${1:-build/ablac.bin}
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/build/action-operands"
mkdir -p "$out"
printf '%s\n' 'compileCapabilities = ["environment", "filesystem.read"]' >"$out/abla.toml"
main="$out/main.ab"
log="$out/errors"
reject() {
    local file=$1 line=$2 op=$3
    if "$compiler" --emit-llvm "$main" >/dev/null 2>"$log" ||
        [[ $(grep -c '^error\[' "$log") != 1 ]] ||
        ! grep -Fxq "  --> $file:$line:1" "$log" ||
        ! grep -Fq 'does not produce a value' "$log" ||
        ! grep -F 'help: ' "$log" | grep -F "remove \`$op\`" >/dev/null ||
        grep -Fq inferred "$log"; then
        echo "unexpected error for $op in $file" >&2
        cat "$log" >&2
        exit 1
    fi
}
grants() {
    printf '%s\n' 'import "abla/compiler"' "#compilerGrant(\"environment\")$1" '#compilerGrant("filesystem.read")' 'fun main: int = 0' >"$main"
}
for op in '*' '+' '==' '&&' '-'; do
    grants "$op"
    reject "$main" 2 "$op"
done
grants ''
"$compiler" --emit-llvm "$main" >/dev/null
# An imported module with ordinary compile functions, including an inferred void.
printf '%s\n' 'import "./actions.ab"' 'fun main: int = 0' >"$main"
for op in '*' '&&'; do
    printf '%s\n' 'compile fun a() {}' 'compile fun b(): void {}' "#a() $op #b()" >"$out/actions.ab"
    reject "$out/actions.ab" 3 "$op"
done
printf '%s\n' 'compile fun a(): int = 2' 'compile fun b(): int = 3' '#a() * #b()' >"$out/actions.ab"
"$compiler" --emit-llvm "$main" >/dev/null
# An incompatible pair of real values still gets the normal type diagnostic,
# with the place of the expression in the imported module.
printf '%s\n' 'compile fun a(): int = 2' 'compile fun b(): string = "x"' '#a() * #b()' >"$out/actions.ab"
if "$compiler" --emit-llvm "$main" >/dev/null 2>"$log"; then exit 1; fi
grep -Fq 'arithmetic.type@' "$log"
grep -Fxq "  --> $out/actions.ab:3:1" "$log"
