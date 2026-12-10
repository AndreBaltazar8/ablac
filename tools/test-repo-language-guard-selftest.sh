#!/usr/bin/env bash
# Exercise the guard against an isolated index without modifying this repo.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/abla-language-guard.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/tools"
cp "$root/tools/repo-language-inventory.sh" "$root/tools/test-repo-language-guard.sh" "$scratch/tools/"
cd "$scratch"
git init -q
git config core.autocrlf false
interpreter='py'"thon3"
suffix=p"y"
legacy="legacy.$suffix"
added="new.$suffix"
printf '#!/usr/bin/env %s\n' "$interpreter" >"$legacy"
printf '#!/bin/sh\n%s -c pass\n' "$interpreter" >legacy.sh
git add tools "$legacy" legacy.sh
expect_blocked() {
    local name=$1 output
    if output=$(bash tools/test-repo-language-guard.sh 2>&1); then
        printf 'language guard self-test: accepted %s\n' "$name" >&2; exit 1
    fi
    [[ $output == *"$name"* ]] || { printf 'language guard self-test: missing path %s\n' "$name" >&2; exit 1; }
}
expect_blocked "$legacy"
expect_blocked legacy.sh
git rm --cached -q "$legacy" legacy.sh
bash tools/test-repo-language-guard.sh >/dev/null
printf 'pass\n' >"$added"
git add "$added"
expect_blocked "$added"
git rm --cached -q "$added"
printf '#!/usr/bin/env -S %s -I\n' "$interpreter" >new-tool
git add new-tool
expect_blocked new-tool
git rm --cached -q new-tool
printf '#!/bin/sh\n%s -c pass\n' "$interpreter" >new-call.sh
git add new-call.sh
expect_blocked new-call.sh
git rm --cached -q new-call.sh
printf '#!/bin/sh\n./helper.%s\n' "$suffix" >direct-helper.sh
git add direct-helper.sh
expect_blocked direct-helper.sh
git rm --cached -q direct-helper.sh
printf '/usr/bin/%s -c pass\n' "$interpreter" >'new executable'
chmod +x 'new executable'
git add 'new executable'
expect_blocked 'new executable'
git rm --cached -q 'new executable'
perl_name='pe'"rl"
perl_script=new.p"l"
perl_module=Fixture.p"m"
printf '1;\n' >"$perl_script"
printf 'package Fixture;\n1;\n' >"$perl_module"
printf '#!/usr/bin/env -S %s5.38.2 -w\n' "$perl_name" >new-versioned-tool
printf '#!/bin/sh\n/usr/bin/%s -e 0\n' "$perl_name" >new-inline-call.sh
printf '#!/bin/sh\n./%s\n' "$perl_script" >new-script-helper.sh
for rejected in "$perl_script" "$perl_module" new-versioned-tool new-inline-call.sh new-script-helper.sh; do
    git add "$rejected"
    expect_blocked "$rejected"
    git rm --cached -q "$rejected"
done
# A comment is not an invocation and must not require an entry.
printf '#!/bin/sh\n# %s and %s are mentioned here\necho ok\n' "$interpreter" "$perl_name" >comment.sh
git add comment.sh
bash tools/test-repo-language-guard.sh >/dev/null
echo 'language guard: every addition fails and a tree without any passes'
