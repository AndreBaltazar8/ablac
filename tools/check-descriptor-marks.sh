#!/usr/bin/env bash
# The 37 descriptor declarations listed in tools/descriptor-trusted-only.tsv (file, kind, name, help) are refused outside trusted
# code (#1310). They take a descriptor by number or wrap one; the list does not have every declaration that does. In the standard library given (default: stdlib), each has
# exactly one `@__abla_trusted_only("error: <its help in the list>")` directly above it, and no declaration whose help is about descriptors, or
# about where a HostSocket comes from, is missing from the list. Marks for other reasons, warnings among them, are not looked at.
#   check-descriptor-marks.sh [stdlib]
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
list=$root/tools/descriptor-trusted-only.tsv
stdlib=${1:-$root/stdlib}
fail() { echo "descriptor marks: $1" >&2; exit 1; }

expected=$(awk -F'\t' 'NR > 1 { print $1 "\t" $3 }' "$list" | sort)
[[ $(wc -l <<< "$expected") == 37 ]] || fail "the list has $(wc -l <<< "$expected") declarations, not 37"
# (The compiler prints one help text once per build: a shared one would leave the second error without any.)
shared=$(awk -F'\t' 'NR > 1 { print $4 }' "$list" | sort | uniq -d)
[[ -z $shared ]] || fail "two declarations share this help: $shared"
[[ -z $(uniq -d <<< "$expected") ]] || fail "listed twice: $(uniq -d <<< "$expected" | head -3)"

# <file> <name> <phase> <why> <help> for each marked declaration, why being "descriptor" when its help says so. A mark that is split
# over lines, or not followed by a declaration, gives no name, so its declaration is missing below.
marks=$(cd "$stdlib" && find abla -name '*.ab' -print0 | sort -z | xargs -0 awk '
    /^[[:space:]]*@__abla_trusted_only/ {
        if (mark != "") print FILENAME "\t?two marks\t-\tdescriptor\t"
        mark = $0
        next
    }
    mark != "" && /^[[:space:]]*@/ { next }
    mark != "" {
        name = $0
        sub(/^[[:space:]]*/, "", name)
        while (sub(/^(private|trusted|noescape|inline|noinline|resource|operator) /, "", name)) {}
        sub(/^(class|fun|extern(:"[a-z]+")? fun) /, "", name)
        sub(/[(<:].*/, "", name)
        phase = mark
        if (!sub(/^.*@__abla_trusted_only\("/, "", phase)) phase = "error"
        sub(/[ :"].*/, "", phase)
        why = (mark ~ /a descriptor number is a capability|a HostSocket comes from/) ? "descriptor" : "other"
        help = mark
        if (!sub(/^.*@__abla_trusted_only\("[^:"]*: */, "", help)) help = ""
        sub(/"\)[[:space:]]*$/, "", help)
        print FILENAME "\t" name "\t" phase "\t" why "\t" help
        mark = ""
    }')

while IFS=$'\t' read -r file name; do
    found=$(awk -F'\t' -v file="$file" -v name="$name" '$1 == file && $2 == name { print $3 }' <<< "$marks")
    [[ -n $found ]] || fail "$file: $name has no mark"
    listed=$(awk -F'\t' -v file="$file" -v name="$name" 'NR > 1 && $1 == file && $3 == name { print $4 }' "$list")
    written=$(awk -F'\t' -v file="$file" -v name="$name" '$1 == file && $2 == name { print $5 }' <<< "$marks")
    [[ $found == error ]] || fail "$file: $name is marked '$(tr '\n' ' ' <<< "$found")', not once as error"
    [[ -n $listed && $written == "$listed" ]] || fail "$file: the help of $name is not the one listed: $written"
done <<< "$expected"
about=$(awk -F'\t' '$4 == "descriptor" { print $1 "\t" $2 }' <<< "$marks" | sort)
[[ $about == "$expected" ]] || fail "the marks about descriptors and the list differ: $(diff <(echo "$expected") <(echo "$about") | head -6)"
echo "descriptor marks: 37 declarations are trusted-only, as errors"
