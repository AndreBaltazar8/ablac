#!/usr/bin/env bash
# Code that compile-time code generates (compiler.generateModule, `<generated:...>`) may name a module's `private` function by its full
# module-qualified name (`__abla_module_<hex>__name`) only when that module is in the package of the module whose code asked for the
# generation (src/module.ab: bootstrapGeneratedFullNameRefusal). A dependency's generated code that names the root's private function
# is E_NAME_PRIVATE; the root's own generated code naming the root's private function builds and runs.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/generated-full-names"
rm -rf "$out"
mkdir -p "$out"
export ABLA_PACKAGE_CACHE="$out/cache"
fail() { echo "generated full names: $1" >&2; exit 1; }

repository() {
    local directory=$1 name=$2 source=$3
    mkdir -p "$directory/src"
    git -C "$directory" init --quiet --initial-branch=main
    git -C "$directory" config user.name 'Abla package test'
    git -C "$directory" config user.email 'abla-package-test@example.invalid'
    printf 'name = "%s"\nversion = "0.1.0"\nentry = "src/%s.ab"\n' "$name" "$name" > "$directory/abla.toml"
    printf '%s\n' "$source" > "$directory/src/$name.ab"
}
commit() { git -C "$1" add -A && git -C "$1" commit --quiet -m "$2"; }
provider() {
    printf 'compile fun %s(): ImportSource = gitImportSource("%s", "%s", "branch", "main")\n' "$2" "$3" "$4" > "$1"
}
hex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
secret="__abla_module_$(hex project/src/main.ab)__secret"

# application <case> <dependency> <main.ab body>: a root whose main.ab declares a private `secret()` and runs main.
application() {
    local case=$1 dependency=$2 body=$3
    local project="$out/$case/application"
    mkdir -p "$project/src"
    printf 'name = "generated-app"\nversion = "0.1.0"\nentry = "src/main.ab"\n' > "$project/abla.toml"
    provider "$project/src/provider.ab" dependencySource "$dependency" "$out/$case/$dependency"
    printf '%s\n' "$body" > "$project/src/main.ab"
}
build() {
    local project="$out/$1/application"
    status=0
    { "$compiler" package update --project "$project" &&
      "$compiler" build --project "$project" --fast --no-cache --offline &&
      "$project/build/generated-app"; } > "$out/$1.log" 2>&1 || status=$?
}

# A dependency's generated code names the root's private function: refused.
repository "$out/cross/dep" dep "import \"abla/compiler\"
#compilerGenerateModule(\"gen\", \"fun leak(): int = $secret()\\n\")
fun dependencyValue(): string = \"\${leak()}\""
commit "$out/cross/dep" dependency
application cross dep 'import "abla/io"
import "provider.ab"
import dependencySource()
private fun secret(): int = 5
fun main { println("v=${dependencyValue()} ${secret()}") }'
build cross
[[ $status != 0 ]] || fail "a dependency's generated code reached the root's private function: $(grep -m1 'v=' "$out/cross.log")"
grep -q "error\[E_NAME_PRIVATE\]: \`secret\` is private to .*main.ab" "$out/cross.log" || fail "cross: no E_NAME_PRIVATE naming secret: $(grep -m3 'error' "$out/cross.log")"

# The root's own generated code names the root's private function: builds and runs.
repository "$out/same/dep" dep 'fun dependencyValue(): string = "7"'
commit "$out/same/dep" dependency
application same dep "import \"abla/io\"
import \"abla/compiler\"
import \"provider.ab\"
import dependencySource()
private fun secret(): int = 5
#compilerGenerateModule(\"gen\", \"fun own(): int = $secret()\\n\")
fun main { println(\"v=\${dependencyValue()} \${own()}\") }"
build same
[[ $status == 0 ]] || fail "same: the root's generated code naming its own private function was refused: $(grep -m3 'error' "$out/same.log")"
grep -q "v=7 5" "$out/same.log" || fail "same: not 'v=7 5': $(grep -m2 'v=' "$out/same.log")"
echo "generated full names: generated code reaches a private function of its own package, not of another"
