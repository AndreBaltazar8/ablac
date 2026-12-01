#!/usr/bin/env bash
# Whose manifest authorizes compile-time code (docs/compile-time.md, "denied by default"): only the entry's, never the runtime's or the standard library's,
# and a manifest outside the grammar stops the build instead of reading as one with no list.
#   - a standard-library root whose own abla.toml lists `environment` grants a program with no list of its own nothing (--emit-llvm loads the runtime first);
#   - the same program with its own list still builds;
#   - an abla.toml outside the grammar is an E_PACKAGE_MANIFEST error, with --emit-llvm and with build; the same file inside the grammar builds.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/compile-authority"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "compile-authority: $*" >&2; exit 1; }

# A standard-library root with a manifest of its own that grants `environment`: the real library, linked in.
mkdir -p "$out/sysroot"
ln -s "$root/stdlib/abla" "$out/sysroot/abla"
printf 'visibility = "imports"\ncompileCapabilities = ["environment"]\n' > "$out/sysroot/abla.toml"

project() { mkdir -p "$out/$1"; cp "$root/tests/cases/capabilities/environment.ab" "$out/$1/main.ab"; }
project none; project own; project empty; project bad; project bad-build
printf 'compileCapabilities = ["environment"]\n' > "$out/own/abla.toml"
printf 'compileCapabilities = []\n' > "$out/empty/abla.toml"
printf 'name = """x\ny"""\ncompileCapabilities = ["environment"]\n' > "$out/bad/abla.toml"
cp "$out/bad/abla.toml" "$out/bad-build/abla.toml"

emit() { # DIR STDLIB: --emit-llvm of DIR/main.ab, log in DIR/emit.log; the exit status
    local status=0
    (cd "$out/$1" && ABLA_STDLIB=$2 ABLA_COMPILE_TEST_INPUT=first timeout 120 "$compiler" --emit-llvm main.ab > emit.ll 2> emit.log) || status=$?
    return $status
}

# The standard library's own list authorizes nothing for a program without one (none: no manifest; empty: an empty list).
for name in none empty; do
    if emit $name "$out/sysroot"; then fail "$name: the standard library's manifest granted the program's compile-time code"; fi
    grep -q 'compile.capability-not-authorized' "$out/$name/emit.log" || fail "$name: no compile.capability-not-authorized: $(head -3 "$out/$name/emit.log")"
done
# Its own list authorizes it, with that standard library or the plain one.
emit own "$out/sysroot" || fail "own: the program's own list did not authorize it: $(head -3 "$out/own/emit.log")"
emit own "$root/stdlib" || fail "own, plain standard library: $(head -3 "$out/own/emit.log")"

# A relative entry is read against the working directory: the manifest is the one nearest the program, not the working directory's own.
mkdir -p "$out/par/sub1" "$out/par/sub2" "$out/rel/cwd" "$out/rel/other"
printf 'compileCapabilities = ["environment"]\n' > "$out/par/abla.toml"
cp "$root/tests/cases/capabilities/environment.ab" "$out/par/sub2/main.ab"
printf 'compileCapabilities = ["environment"]\n' > "$out/rel/cwd/abla.toml"
cp "$root/tests/cases/capabilities/environment.ab" "$out/rel/other/main.ab"
relative() { # DIR ENTRY: --emit-llvm of ENTRY from DIR, log in DIR/rel.log; the exit status
    local status=0
    (cd "$out/$1" && ABLA_STDLIB="$root/stdlib" ABLA_COMPILE_TEST_INPUT=first timeout 120 "$compiler" --emit-llvm "$2" > rel.ll 2> rel.log) || status=$?
    return $status
}
# The working directory grants, the program lies beside it with no manifest of its own: refused, however the path is written.
if relative rel/cwd ../other/main.ab; then fail "rel: ../other/main.ab took the working directory's manifest"; fi
grep -q 'compile.capability-not-authorized' "$out/rel/cwd/rel.log" || fail "rel: no compile.capability-not-authorized: $(head -3 "$out/rel/cwd/rel.log")"
if relative rel/cwd ../cwd/../other/main.ab; then fail "rel: ../cwd/../other/main.ab took the working directory's manifest"; fi
# The nearest manifest above a relative entry is found: from par/sub2 as main.ab, and from par/sub1 as ../sub2/main.ab.
relative par/sub2 main.ab || fail "par/sub2: main.ab did not find par's manifest: $(head -3 "$out/par/sub2/rel.log")"
relative par/sub1 ../sub2/main.ab || fail "par/sub1: ../sub2/main.ab did not find par's manifest: $(head -3 "$out/par/sub1/rel.log")"

# A manifest outside the grammar stops the build, naming the problem; the same keys inside the grammar build.
if emit bad "$root/stdlib"; then fail "bad: --emit-llvm built with a manifest outside the grammar"; fi
grep -q 'E_PACKAGE_MANIFEST' "$out/bad/emit.log" || fail "bad: no E_PACKAGE_MANIFEST: $(head -3 "$out/bad/emit.log")"
status=0
(cd "$out/bad-build" && ABLA_STDLIB="$root/stdlib" timeout 240 "$compiler" build main.ab -o prog --fast > build.log 2>&1) || status=$?
[[ $status != 0 ]] || fail "bad-build: build succeeded with a manifest outside the grammar"
grep -q 'E_PACKAGE_MANIFEST' "$out/bad-build/build.log" || fail "bad-build: no E_PACKAGE_MANIFEST: $(head -3 "$out/bad-build/build.log")"
echo 'compile authority: only the entry manifest grants; the standard library root grants nothing; an invalid manifest stops the build'
