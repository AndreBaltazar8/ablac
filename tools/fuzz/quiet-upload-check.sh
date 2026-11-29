#!/usr/bin/env bash
# Keeps the fuzz work folders (build/fuzz-abla and build/fuzz-analysis-scalar) out of the workflows' uploads.
#   tools/fuzz/quiet-upload-check.sh [--commands] [GITHUB-DIR [REVIEWED]]
# It reads every .yml and .yaml under .github, the composite actions included, and an action file at the root. It fails for:
# - an action that is not on its list;
# - an upload or cache path whose part before the first wildcard or expression could lead to a work folder (a parent of
#   one, one itself, a prefix of its name), a path with `..`, an absolute or home path, and one it cannot read;
# - a line with a work folder's name;
# - a line that can send files, copy a whole folder or write to release/, unless REVIEWED (upload-reviewed.tsv here) has that
#   file and line; a reviewed line that is no longer there fails too.
# --commands prints those lines in REVIEWED's form. Not covered: what a third-party action does inside, links made while a
# job runs, and scripts that a workflow runs. Runs under bash 3.2.
set -euo pipefail
LC_ALL=C
export LC_ALL
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
commands=0
if [[ ${1:-} == --commands ]]; then commands=1; shift; fi
github=${1:-$here/../../.github}
reviewed=${2:-$here/upload-reviewed.tsv}
[[ -d $github ]] || { echo 'fuzz upload check: no .github folder' >&2; exit 2; }
github=$(cd -- "$github" && pwd)
[[ -f $reviewed ]] || { echo 'fuzz upload check: no reviewed list' >&2; exit 2; }
files=()
while IFS= read -r file; do files+=("$file"); done < <(
    find "$github" -type f \( -name '*.yml' -o -name '*.yaml' \) | sort
    for file in "$github/../action.yml" "$github/../action.yaml"; do [[ ! -f $file ]] || printf '%s\n' "$file"; done)
((${#files[@]} > 0)) || { echo 'fuzz upload check: no workflows' >&2; exit 2; }
# One record a line: what it is, the file, the line number, the text.
records=$(awk '
    function emit(kind, text) { print kind "\t" FILENAME "\t" FNR "\t" text }
    function done() { if (sending && !paths) print "nopath\t" file "\t" start "\t-"; sending = 0; block = 0; paths = 0; plain = 0 }
    FNR == 1 { done(); file = FILENAME }
    { sub(/\r$/, "") }
    /\t/ { emit("unread", "a tab") }
    /^[[:space:]]*#/ { next }
    {
        line = $0; sub(/^ */, "", line); sub(/ *$/, "", line)
        match($0, /^ */); indent = RLENGTH
        if (line ~ /fuzz-(abla|analysis-scalar)/) emit("named", line)
        if (line ~ /(^|[^A-Za-z0-9_-])gh +(release|api|gist|run|workflow|cache|pr|issue|attestation)( |$)/ ||
            line ~ /(curl|wget|Invoke-WebRequest|Invoke-RestMethod|iwr|irm).*( -T| -F| -d|--upload|--form|--data|--post|-Method|-InFile|-Body|-X)/ ||
            line ~ /(^|[^A-Za-z0-9_.\/-])(scp|sftp|rsync|rclone|aws|gsutil|gcloud|az|s3cmd|oras|skopeo|twine|wrangler|netlify|nc|ftp) / ||
            line ~ /(docker|podman|buildah) (push|login)/ || line ~ /(npm|cargo|nix) (publish|copy)/ || line ~ /cachix (push|watch)/ ||
            line ~ /git +(-[^ ]+ +[^ ]+ +)*push( |$)/ ||
            line ~ /GITHUB_STEP_SUMMARY|ACTIONS_RUNTIME_TOKEN|ACTIONS_RESULTS_URL|ACTIONS_CACHE_URL/ ||
            line ~ /(^|[^A-Za-z0-9_.-])(cp|mv|rsync|tar|zip|7z|ln|Copy-Item|Move-Item|Compress-Archive)( .*)? ["\047]?(\.\/)?(build\/?|build\/\*+|build\/\.|\.\/?|\*+)["\047]?( |$|;|\))/ ||
            line ~ /(>|(cp|mv|tar|zip|ln|rsync) .*)[ "\047]release\/|release-flatten-artifacts|sign-release|release-sbom/ ||
            line ~ /subject-path:/) emit("command", line)
        if (block) {
            if (line == "") next
            if (indent > key) { emit("path", line); paths++; next }
            block = 0
        } else if (plain && line != "" && indent > key) { emit("unread", "a path on several lines"); next }
        plain = 0
        if (line ~ /^- /) { done(); item = line; sub(/^- +/, "", item) } else item = line
        if (line ~ /uses/ && line ~ /[{]/ && line !~ /^(- +)?uses: /) emit("unread", "an action in a flow mapping")
        if (line ~ /["\047]uses["\047] *:/) emit("unread", "a quoted key")
        if (item ~ /^uses *:/) {
            action = item; sub(/^uses *: */, "", action); sub(/ +#.*$/, "", action); gsub(/["\047]/, "", action)
            name = action; sub(/@.*$/, "", name)
            emit("action", name)
            if (name ~ /^actions\/(upload-artifact|upload-pages-artifact|cache)(\/|$)/) {
                sending = 1; start = FNR; paths = 0
            }
        }
        if (sending && (line ~ /^(- +)?with *: *[^ #]/ || line ~ /<<:|["\047]path["\047] *:/)) emit("unread", "options this cannot read")
        if (sending && item ~ /^path *:/) {
            key = indent; text = item; sub(/^path *: */, "", text); sub(/ +#.*$/, "", text)
            if (text ~ /^[|>][-+0-9]*$/) block = 1
            else if (text == "") emit("unread", "an empty path")
            else { emit("path", text); paths++; plain = 1 }
        }
    }
    END { done() }
' "${files[@]}")
if ((commands)); then
    while IFS=$'\t' read -r kind file line text; do
        [[ $kind != command ]] || printf '%s\t%s\n' "${file#"$github"/}" "$text"
    done <<< "$records" | sort -u
    exit 0
fi
failed=0 checked=0 sends=0
bad() {
    echo "fuzz upload check: $1" >&2
    failed=1
}
seen=''
while IFS=$'\t' read -r kind file line text; do
    shown=${file#"$github"/}:$line
    case $kind in
        unread) bad "$shown: $text" ;;
        nopath) bad "$shown: an upload or cache step has no path this can read" ;;
        named) bad "$shown: a line names a fuzz work folder" ;;
        action)
            case $text in
                actions/upload-artifact | actions/upload-pages-artifact | actions/cache | actions/cache/save | actions/cache/restore) ;;
                actions/checkout | actions/download-artifact | actions/attest-build-provenance | cachix/install-nix-action) ;;
                ./.github/workflows/* | ./.github/actions/*) [[ $text != *..* ]] || bad "$shown: an action this does not know" ;;
                *) bad "$shown: an action this does not know" ;;
            esac
            ;;
        command)
            sends=$((sends + 1))
            entry="${file#"$github"/}"$'\t'"$text"
            seen+="$entry"$'\n'
            grep -v '^#' "$reviewed" | grep -xF -- "$entry" > /dev/null ||
                bad "$shown: a line that can send, copy or publish files is not in the reviewed list"
            ;;
        path)
            checked=$((checked + 1))
            path=${text#- }
            path=${path#[\"\']}
            path=${path%[\"\']}
            # an exclusion adds nothing to an upload
            [[ $path != '!'* ]] || continue
            case $path in
                .. | ../* | */.. | */../* | /* | '~'* | *\\* | [A-Za-z]:*)
                    bad "$shown: a path outside the checkout, or one this cannot follow"
                    continue
                    ;;
                # (after the check for ..)
                '${{ runner.temp }}/'*) continue ;;
            esac
            path=${path#'${{ github.workspace }}/'}
            while [[ $path == ./* ]]; do path=${path#./}; done
            while [[ $path == *//* ]]; do path=${path%%//*}/${path#*//}; done
            while [[ $path == */./* ]]; do path=${path%%/./*}/${path#*/./}; done
            fixed=${path%%[\*\?\[\{\$\&]*}
            for cases in build/fuzz-abla build/fuzz-analysis-scalar; do
                hit=0
                if [[ -z $fixed || $path == . ]]; then
                    hit=1
                elif [[ $fixed == "$path" ]]; then
                    # no wildcard: itself, a parent, or something inside
                    [[ $cases/ != "${path%/}/"* && ${path%/}/ != "$cases/"* ]] || hit=1
                else
                    [[ $cases/ != "$fixed"* && $fixed != "$cases"* ]] || hit=1
                fi
                ((hit == 0)) || bad "$shown: a path could include $cases"
            done
            ;;
        '') ;;
        *) bad "$shown: a record this cannot read" ;;
    esac
done <<< "$records"
((checked > 0)) || bad 'no upload path was found, so nothing was checked'
while IFS= read -r entry; do
    [[ -n $entry && $entry != '#'* ]] || continue
    printf '%s' "$seen" | grep -xF -- "$entry" > /dev/null || bad "a reviewed line is no longer there: ${entry%%$'\t'*}"
done < "$reviewed"
((failed == 0)) || exit 1
echo "fuzz upload check: $checked paths and $sends reviewed lines leave the fuzz work folders out"
