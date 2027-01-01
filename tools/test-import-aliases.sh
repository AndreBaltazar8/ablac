#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $compiler != /* ]]; then compiler="$project_root/$compiler"; fi
output="$project_root/build/import-alias-tests"
mkdir -p -- "$output"
# The alias rewrites the provider before staged parsing. Its raw parse holds
# a placeholder for $json, which the registered parser must still expand.
mkdir -p "$output/rewritten"
cat > "$output/rewritten/main.ab" <<'MAIN'
import "provider.ab" as p
fun main: int = p.answer()
MAIN
cat > "$output/rewritten/provider.ab" <<'PROVIDER'
import "abla/json"
fun answer(): int {
    val document = $json {"value": 42}
    document.getInt("value")
}
PROVIDER
status=0
"$compiler" run --fast --offline "$output/rewritten/main.ab" || status=$?
[[ $status == 42 ]] || exit 1
# A syntax error in the renamed provider must point back to its original text.
printf 'fun answer(): int {\n    val n = 1 +\n    )\n    n\n}\n' > "$output/rewritten/provider.ab"
status=0
"$compiler" --emit-llvm --offline "$output/rewritten/main.ab" > /dev/null 2> "$output/rewritten/error" || status=$?
[[ $status == 1 ]] || exit 1
grep -Fq 'error[E_PARSE_EXPRESSION]' "$output/rewritten/error"
grep -Fq 'provider.ab:3:5' "$output/rewritten/error"


"$compiler" build \
    "$project_root/tests/cases/modules/import-aliases.ab" \
    -o "$output/program" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

# A target subparser is registered only during the staged module pass. Locals
# following its raw invocation must never leak into the preliminary module
# interface or collide across otherwise independent unqualified imports.
"$compiler" build \
    "$project_root/tests/cases/modules/subparser-discovery-locals.ab" \
    -o "$output/subparser-discovery-locals" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/subparser-discovery-locals"
subparser_discovery_status=$?
set -e
[[ $subparser_discovery_status -eq 33 ]] || exit 1

"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/import-aliases.ab" \
    > "$output/original.ll"
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/import-aliases-renamed.ab" \
    > "$output/renamed.ll"
rg '^define hidden void @abla_fn_' "$output/original.ll" >/dev/null
rg '^define internal .* @abla_fn_.*_direct\(' "$output/original.ll" \
    | sed -E 's/\(.*//' | sort > "$output/original-symbols"
rg '^define hidden void @abla_fn_' "$output/renamed.ll" >/dev/null
rg '^define internal .* @abla_fn_.*_direct\(' "$output/renamed.ll" \
    | sed -E 's/\(.*//' | sort > "$output/renamed-symbols"
cmp "$output/original-symbols" "$output/renamed-symbols"
[[ $(wc -l < "$output/original-symbols") -gt 2 ]] || exit 1

"$compiler" build \
    "$project_root/tests/cases/modules/import-alias-externs.ab" \
    -o "$output/import-alias-externs" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/import-alias-externs"
alias_externs_status=$?
set -e
[[ $alias_externs_status -eq 42 ]] || exit 1

"$compiler" build \
    "$project_root/tests/cases/modules/import-alias-plain.ab" \
    -o "$output/import-alias-plain" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/import-alias-plain"
alias_plain_status=$?
set -e
[[ $alias_plain_status -eq 42 ]] || exit 1

# A member, parameter (and named argument), local or lambda parameter named
# like a top-level declaration of its module, at run time and under `#`.
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build \
        "$project_root/tests/cases/modules/import-alias-members.ab" \
        -o "$output/import-alias-members-$mode" --no-cache
    set +e
    members_output=$("$project_root/tools/run-limited.sh" "$output/import-alias-members-$mode")
    members_status=$?
    set -e
    [[ $members_status -eq 42 ]] ||
        { echo "import aliases: members ($mode) exited with $members_status, printed:"; echo "$members_output"; exit 1; }
done

check_invalid() {
    local fixture=$1
    local code=$2
    set +e
    "$compiler" --emit-llvm \
        "$project_root/tests/cases/modules/$fixture.ab" \
        > "$output/$fixture.ll" 2> "$output/$fixture.err"
    local invalid_status=$?
    set -e
    [[ $invalid_status -ne 0 ]] || exit 1
    grep -q "error\[$code\]:" "$output/$fixture.err"
}

check_invalid invalid-import-alias-value E_IMPORT_ALIAS_USED_AS_VALUE
check_invalid invalid-import-alias-member E_IMPORT_ALIAS_MEMBER_UNKNOWN
check_invalid invalid-import-alias-duplicate E_IMPORT_ALIAS_DUPLICATE
check_invalid invalid-import-alias-invalid E_IMPORT_ALIAS_INVALID
check_invalid invalid-import-alias-declaration-collision E_IMPORT_ALIAS_DECLARATION_COLLISION
check_invalid \
    invalid-import-alias-target-duplicate E_IMPORT_ALIAS_TARGET_DUPLICATE
check_invalid \
    invalid-import-unqualified-ambiguous E_IMPORT_UNQUALIFIED_AMBIGUOUS

set +e
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/invalid-import-alias-transitive.ab" \
    > "$output/transitive.ll" 2> "$output/transitive.err"
transitive_status=$?
set -e
[[ $transitive_status -ne 0 ]] || exit 1
grep -q 'identifier:privateLeft' "$output/transitive.err"

# A compile fun can call through an alias spelled like a library function.
echo 'fun number(): int = 6' >"$output/lib.ab"
cat >"$output/compile-alias.ab" <<'AB'
import "lib.ab" as bytes
compile fun size(): int = bytes.number()
val n = #size()
fun main: int = if (n == 6) 0 else 1
AB
"$compiler" build "$output/compile-alias.ab" -o "$output/compile-alias"
"$output/compile-alias"
sed 's/bytes.number()/bytes.missing()/' "$output/compile-alias.ab" >"$output/missing.ab"
if "$compiler" --emit-llvm "$output/missing.ab" >"$output/bad.ll" 2>"$output/bad.err"; then exit 1; fi
grep -qF 'E_IMPORT_ALIAS_MEMBER_UNKNOWN' "$output/bad.err"

"$project_root/tools/test-generated-cross-module-diagnostics.sh" "$compiler"

# `compiler.function("compute")` finds the function when another file aliases its module, and a name nothing declares
# makes the worker's build false.
rm -rf "$output/worker"; mkdir -p "$output/worker"
cp "$project_root/tests/cases/wasm-worker-loader/"{compute.ab,abla.toml} "$output/worker/"
printf '%s\n' 'import "compute.ab" as other' > "$output/worker/side.ab"
for name in compute missing; do
    { echo 'import "./side.ab"'
      sed -e "s/compiler.function(\"compute\")/compiler.function(\"$name\")/" -e 's#"[./]*build/wasm-worker-loader"#"out"#' \
          "$project_root/tests/cases/wasm-worker-loader/build.ab"; } > "$output/worker/build.ab"
    status=0
    "$compiler" build --fast "$output/worker/build.ab" -o "$output/worker/program" --no-cache > "$output/worker/$name.log" 2>&1 || status=$?
    [[ $status -eq 0 ]] ||
        { echo "import aliases: compiler.function(\"$name\") exited with $status"; cat "$output/worker/$name.log"; exit 1; }
    built=0
    "$output/worker/program" || built=$?
    if [[ $name == compute ]]; then [[ $built -eq 0 ]]; else [[ $built -eq 1 ]]; fi ||
        { echo "import aliases: the worker build of \"$name\" gave $built"; exit 1; }
done

# An export finds it by its source name too.
{ echo 'import "./side.ab"'; echo 'import "./compute.ab"'; echo 'import "abla/compiler"'
  echo '#compiler.exportFunction(compiler.findFunction("compute"), "exported_compute")'; } > "$output/worker/export.ab"
"$compiler" --emit-llvm "$output/worker/export.ab" > "$output/worker/export.ll"
grep -qE '^(define .*@exported_compute\(|@exported_compute = )' "$output/worker/export.ll" ||
    { echo 'import aliases: an export beside an alias is missing'; exit 1; }

# So do the types reflection names inside another's type arguments (`compiler.typeConformsTo(money, "Ordered<Money>")`).
rm -rf "$output/generics"; cp -R "$project_root/tests/cases/generics" "$output/generics"
printf '%s\n' 'import "interfaces.ab" as other' > "$output/generics/side.ab"
{ echo 'import "side.ab"'; cat "$project_root/tests/cases/generics/main.ab"; } > "$output/generics/main.ab"
status=0
"$compiler" run --fast "$output/generics/main.ab" > "$output/generics.log" 2>&1 || status=$?
[[ $status -eq 42 ]] || { echo "import aliases: generics beside an alias exited with $status"; tail -20 "$output/generics.log"; exit 1; }

# A program that builds without the alias builds with it, and gives the same result: what an unaliased module passes on,
# an extension of a generic class, a built-in type a library function is named like, and an overload that isn't imported.
beside_alias() {
    local name=$1 status=0
    printf '%s\n' 'import "lib.ab" as other' > "$output/beside/$name/side.ab"
    { echo 'import "side.ab"'; cat "$output/beside/$name/program.ab"; } > "$output/beside/$name/main.ab"
    "$compiler" run --fast "$output/beside/$name/main.ab" > "$output/beside/$name.log" 2>&1 || status=$?
    [[ $status -eq 42 ]] || { echo "import aliases: $name beside an alias exited with $status"; cat "$output/beside/$name.log"; exit 1; }
}
rm -rf "$output/beside"; mkdir -p "$output/beside/"{reexport,receiver,nested,transitive,carried,overload}
cd "$output/beside"
printf '%s\n' 'fun answer(): int = 42' > reexport/lib.ab
printf '%s\n' 'export import "lib.ab"' > reexport/facade.ab
printf '%s\n' 'import "facade.ab"' 'fun main: int = answer()' > reexport/program.ab
printf '%s\n' 'class Box<T>(val item: T)' 'fun Box<int>.twice(): int = this.item * 2' > receiver/lib.ab
printf '%s\n' 'import "lib.ab"' 'fun Box<int>.half(): int = this.item / 2' \
    'fun main: int = Box(20).twice() + Box(4).half()' > receiver/program.ab
# The lexer gives the receiver's closing >> as a single token.
printf '%s\n' 'class Box<T>(val item: T)' 'fun Box<Box<string>>.label(): int = 42' > nested/lib.ab
printf '%s\n' 'import "lib.ab"' 'fun main: int = Box(Box("s")).label()' > nested/program.ab
# Receiver types follow plain imports even when another importer aliases their module.
printf '%s\n' 'class Box(val n: int)' > transitive/lib.ab
printf '%s\n' 'import "lib.ab"' 'fun answer(): int = 21' > transitive/mid.ab
printf '%s\n' 'import "mid.ab"' 'fun Box.twice(): int = this.n * 2' 'fun value(): int = answer()' > transitive/ext.ab
printf '%s\n' 'import "ext.ab"' 'import "lib.ab"' 'fun main: int = Box(value()).twice()' > transitive/program.ab
printf '%s\n' 'export import "abla/uint256"' 'class Wrap(val n: uint256)' > carried/lib.ab
printf '%s\n' 'import "lib.ab"' 'fun main: int = if (Wrap(uint256(42)).n.toU64() == u64(42)) 42 else 1' > carried/program.ab
printf '%s\n' 'fun score(value: any): int = 42' > overload/lib.ab
printf '%s\n' 'fun score(value: string): int = 7' > overload/hidden.ab
printf '%s\n' 'import "hidden.ab"' 'fun useful(): int = 3' > overload/other.ab
printf '%s\n' 'import "lib.ab"' 'import "other.ab"' 'fun main: int = score("text")' > overload/program.ab
cd "$project_root"
for name in reexport receiver nested transitive carried overload; do beside_alias "$name"; done
# This must not put Box in scope in ordinary annotations.
transitive=$output/beside/transitive
echo 'fun unrelated(b: Box): int = 0' >> "$transitive/ext.ab"
if "$compiler" --emit-llvm "$transitive/main.ab" > "$transitive/error.log" 2>&1; then
    echo 'import aliases: a receiver made an unimported type visible'; exit 1
fi
grep -qE 'E_NAME_NOT_IMPORTED|No type called .Box.' "$transitive/error.log" || { cat "$transitive/error.log"; exit 1; }

# The implicit comparison and decimal conversion calls must follow the
# standard module's prefix even when the caller uses its ordinary name.
for type in uint256 int256 uint128 int128; do
    mkdir -p "$output/$type"
    cat > "$output/$type/main.ab" <<EOF_WIDE
import "abla/$type" as big
fun check(): bool {
    val a = big.$type(3)
    val b = big.$type(4)
    "\$a" == "3" && a < b && a <= b && b > a && b >= a && a == a && a != b
}
fun main: int = if (check()) 42 else 1
EOF_WIDE
    status=0
    "$compiler" run --fast "$output/$type/main.ab" > "$output/$type.log" 2>&1 || status=$?
    [[ $status == 42 ]] || { cat "$output/$type.log"; echo "aliased $type exited with $status"; exit 1; }
done
wide=$output/uint256
echo 'import "abla/uint256" as other' > "$wide/side.ab"
sed -e '1c\
import "side.ab"\
import "abla/uint256"' -e 's/big\.//g' -e 's/if (check())/if (#check() \&\& check())/' "$wide/main.ab" > "$wide/plain.ab"
# An empty cache: a program `run` has kept from an earlier run of this test prints no trace of its compile.
rm -rf "$wide/cache"
for mode in interp jit; do
    status=0
    ABLA_CACHE_DIR="$wide/cache" ABLA_COMPILE_EVAL=$mode ABLA_COMPILE_EVAL_TRACE=1 "$compiler" run --fast "$wide/plain.ab" > "$wide/$mode.log" 2>&1 || status=$?
    [[ $status == 42 ]] || { cat "$wide/$mode.log"; echo "plain uint256 beside an alias ($mode) exited with $status"; exit 1; }
done
grep -Fq 'note[ct-jit]: native at ' "$wide/jit.log" || { cat "$wide/jit.log"; exit 1; }

printf '%s\n' \
    'import aliases: qualified values/calls/types + members named like top-level names + isolation + canonical identities + diagnostics passed'
