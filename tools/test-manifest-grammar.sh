#!/usr/bin/env bash
# The grammar of abla.toml and abla.lock the compiler's readers understand (src/manifest_grammar.ab, #1139 area 2, round 2): the minimal files that the readers read differently
# from a TOML parser are refused, the forms the repository's own manifests and locks use are admitted, and every abla.toml and abla.lock that git tracks in this repository is
# admitted (a few test fixtures are meant to be bad: tests/cases/manifest-grammar/fixtures.txt lists them), and the compiler itself refuses a project whose manifest is outside it.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/manifest-grammar
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/manifest-grammar/main.ab -o "$out/main" --fast --no-cache
result=$(tools/run-limited.sh "$out/main" | tail -1) || { echo "manifest grammar failed: $result" >&2; "$out/main" | head -20 >&2; exit 1; }
[[ $result == 'manifest grammar ok' ]] || { echo "manifest grammar: $result" >&2; exit 1; }
mapfile -t files < <(git ls-files | grep -E '(^|/)abla\.(toml|lock)$' | grep -vxFf tests/cases/manifest-grammar/fixtures.txt)
[[ ${#files[@]} -ge 100 ]] || { echo "manifest grammar: only ${#files[@]} manifests found" >&2; exit 1; }
problems=$("$out/main" "${files[@]}" || true)
[[ -z $problems ]] || { echo "manifest grammar: the repository has manifests the readers would refuse:" >&2; echo "$problems" | head -20 >&2; exit 1; }
echo "ok   the manifest grammar refuses what the readers misread and admits ${#files[@]} manifests and locks of the repository"
# The compiler refuses a project whose manifest is outside the grammar, naming the line, and builds the same project without the line.
project=$out/project
mkdir -p "$project/src"
printf 'fun main: int = 0\n' > "$project/src/main.ab"
printf 'name = "grammar-project"\nentry = "src/main.ab"\n' > "$project/abla.toml"
"$compiler" build --project "$project" -o "$out/good" --fast --no-cache > "$out/good.log" 2>&1 || { echo "manifest grammar: a plain manifest did not build" >&2; cat "$out/good.log" >&2; exit 1; }
printf 'name = "grammar-project"\nentry = "src/main.ab"\n\n[extra]\ncompileCapabilities = ["process.io"]\n' > "$project/abla.toml"
if "$compiler" build --project "$project" -o "$out/bad" --fast --no-cache > "$out/bad.log" 2>&1; then
    echo "manifest grammar: a manifest with a capability under another table built" >&2
    exit 1
fi
grep -q 'error\[E_PACKAGE_MANIFEST\].*line 5' "$out/bad.log" || { echo "manifest grammar: the refusal does not name E_PACKAGE_MANIFEST and the line:" >&2; cat "$out/bad.log" >&2; exit 1; }
# ... and gives the line as a place an editor reads, as a source error does.
grep -q '^  --> .*abla\.toml:5:1$' "$out/bad.log" || { echo "manifest grammar: the refusal has no '  --> abla.toml:5:1' place:" >&2; cat "$out/bad.log" >&2; exit 1; }
# A lock within the grammar whose record is not valid (here no digest) is refused at the record's line, naming the key.
lockProject=$out/lock-project
mkdir -p "$lockProject"
printf 'name = "lock-project"\nentry = "main.ab"\n' > "$lockProject/abla.toml"
printf 'import "package/alpha"\n\nfun main: int = 0\n' > "$lockProject/main.ab"
printf 'version = 2\n\n[[package]]\nname = "alpha"\nprovider = "git"\nidentity = "git:https://127.0.0.1:9/alpha.git"\nsource = "https://127.0.0.1:9/alpha.git"\nselector-kind = "tag"\nselector = "v1"\nrevision = "%s"\nentry = "src/alpha.ab"\n' "$(printf 'a%.0s' {1..40})" > "$lockProject/abla.lock"
if (cd "$lockProject" && ABLA_PACKAGE_CACHE=$PWD/.package-cache "$compiler" build main.ab --offline -o out --fast --no-cache) > "$out/lock.log" 2>&1; then
    echo "manifest grammar: a lock record with no digest built" >&2
    exit 1
fi
grep -q 'error\[E_PACKAGE_LOCK_INVALID\].*the record at line 3 has no valid `digest`' "$out/lock.log" && grep -q '^  --> .*abla\.lock:3:1$' "$out/lock.log" ||
    { echo "manifest grammar: the invalid lock record is not refused at abla.lock:3:1 naming digest:" >&2; cat "$out/lock.log" >&2; exit 1; }
# The same with CR LF line ends, a comment and a blank line first, and the bad record the second one: each CR LF is one
# line, so its `[[package]]` is line 15.
a40=$(printf 'a%.0s' {1..40}); b40=$(printf 'b%.0s' {1..40})
record() { printf '[[package]]\r\nname = "%s"\r\nprovider = "git"\r\nidentity = "git:https://127.0.0.1:9/%s.git"\r\nsource = "https://127.0.0.1:9/%s.git"\r\nselector-kind = "tag"\r\nselector = "v1"\r\nrevision = "%s"\r\n%sentry = "src/%s.ab"\r\n' "$1" "$1" "$1" "$a40" "$2" "$1"; }
{ printf '# a lock\r\nversion = 2\r\n\r\n'; record alpha "digest = \"$b40\""$'\r\n'; printf '\r\n'; record beta ''; } > "$lockProject/abla.lock"
if (cd "$lockProject" && ABLA_PACKAGE_CACHE=$PWD/.package-cache "$compiler" build main.ab --offline -o out --fast --no-cache) > "$out/lock-crlf.log" 2>&1; then
    echo "manifest grammar: a CR LF lock whose second record has no digest built" >&2
    exit 1
fi
grep -q 'the record at line 15 has no valid `digest`' "$out/lock-crlf.log" && grep -q '^  --> .*abla\.lock:15:1$' "$out/lock-crlf.log" ||
    { echo "manifest grammar: the CR LF lock's second record is not refused at abla.lock:15:1:" >&2; cat "$out/lock-crlf.log" >&2; exit 1; }
# A dependency that hides in a string is not added; the manifest is refused instead.
printf 'name = "grammar-project"\nentry = "src/main.ab"\n\n[dependencies]\nnote = %s\nevil = { git = "https://example.test/e.git", rev = "0123456789abcdef0123456789abcdef01234567" }\n%s\n' "'''" "'''" > "$project/abla.toml"
if "$compiler" package update --project "$project" > "$out/hidden.log" 2>&1; then
    echo "manifest grammar: a dependency in a multi-line string was taken" >&2
    exit 1
fi
grep -q 'error\[E_PACKAGE_MANIFEST\]' "$out/hidden.log" || { echo "manifest grammar: a dependency in a string was not refused as E_PACKAGE_MANIFEST:" >&2; cat "$out/hidden.log" >&2; exit 1; }
echo "ok   the compiler refuses a manifest outside the grammar, and a lock record that is not valid, naming the line as a place"

# A local path in an inline dependency fails at the key, with a supported alternative.
printf 'name = "app"\n[dependencies]\nmylib = { path = "../mylib" }\n' > "$project/abla.toml"
if "$compiler" build --project "$project" > "$out/path.log" 2>&1; then exit 1; fi
grep -F 'line 3: [dependencies] does not support path' "$out/path.log"
grep -F 'gitImportSource with a file:// URL' "$out/path.log"

# A misspelt entry key falls back to src/main.ab, which a library may not have.
mkdir -p "$out/lib/src"
printf 'name = "lib"\nmain = "src/lib.ab"\n' > "$out/lib/abla.toml"
printf 'fun value(): int = 1\n' > "$out/lib/src/lib.ab"
if "$compiler" build --project "$out/lib" --emit object -o "$out/lib.o" > "$out/entry.log" 2>&1; then exit 1; fi
grep -F 'set `entry` in ' "$out/entry.log" | grep -F 'default: src/main.ab'
