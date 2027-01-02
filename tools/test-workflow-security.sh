#!/usr/bin/env bash
# The CI workflows' security rules (#1139 area 6), checked on every file of .github/workflows (bash and awk only):
#   1. no pull_request_target, workflow_run, issue_comment or pull_request_review trigger (untrusted code with secrets);
#   2. a top-level `permissions:` that grants `contents: read` and nothing else;
#   3. a job grants a write permission only in release.yml, and there only contents, id-token and attestations;
#   4. every `uses:` is a local workflow or an action pinned to a full 40-hex commit; third-party actions (not
#      actions/*) must be in the allow list below;
#   5. every actions/checkout sets persist-credentials: false;
#   6. secrets are used only by release.yml, and only the release signing key;
#   6b. a job reads the key only under environment: release-signing, which one job of release.yml names (in any spelling) and no
#      other workflow; that job's first step is exactly $signing_check_step below (github.workflow_ref is master's release.yml,
#      and the tag's commit is in the history of github.sha), with no if:, continue-on-error: or shell: and no defaults: in the
#      file; the job has no continue-on-error, gives the key to one step only (never the whole job) and checks out github.sha alone;
#   7. no `${{ inputs.* }}`, `github.event.*` or `github.head_ref` inside a `run:` script (pass it through env: so a
#      value is data, never shell code);
#   8. no actions/cache, no `cache:` key of a setup action and no self-hosted runner (nothing a pull request could
#      poison for a release to consume).
#   9. release.yml's `wasm-opt`, `prepare`, `sign` and `publish` jobs, release-compiler.yml's `compiler` job (release.yml calls it per platform) and every job of release-linux.yml
#      refuse `source_ref` (a branch or commit built to test the workflow) with `publish_release` on, as their first step: a published release is built from its tag only;
#   3b. in release.yml only the bridge job (a draft release is visible to a push token only; it checks nothing out) and the publish job
#      hold a write permission: the build jobs run the scripts of the tree they check out (the tag, or source_ref when testing);
#  11. release.yml, release-compiler.yml and release-linux.yml download their artifacts without merge-multiple (a file name two artifacts share would be overwritten silently);
#  10. a Nix installer is fetched and checked against a pinned sha256 (the local action .github/actions/install-nix) in the
#      workflows that build release assets (release.yml, release-compiler.yml, release-linux.yml, static-suite.yml, windows-x64-toolchain.yml, windows-arm64-toolchain.yml),
#      never by cachix/install-nix-action alone.
#  12. every job of release.yml after prepare (that needs it, directly or through another job) has an if: with !cancelled(),
#      !failure() and needs.<job>.result == 'success' for each job it needs, as whole terms joined by && (no ||), with needs: and if:
#      each on one line (GitHub's implicit success() skips sign and publish
#      when the optional bridge job up the chain is skipped).
# tools/test-workflow-security.sh [workflow-directory]
# tools/test-workflow-security.sh --controls   each rule is shown to fail on a workflow that breaks it
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# The first step of the job that holds the signing key, exactly (rule 6b): the run is master's release.yml, and the tag's commit
# is in the history of the master commit it runs from. A change to it is a change here too.
signing_check_step=$(cat <<'STEP'
      - name: Refuse any workflow but master's release.yml, and a tag outside master's history
        env:
          WORKFLOW_REF: ${{ github.workflow_ref }}
          RELEASE_TAG: ${{ inputs.tag }}
          GH_TOKEN: ${{ github.token }}
        run: |
          test "$WORKFLOW_REF" = "AndreBaltazar8/ablac/.github/workflows/release.yml@refs/heads/master" || { echo "the signing key signs only for AndreBaltazar8/ablac/.github/workflows/release.yml@refs/heads/master, not $WORKFLOW_REF" >&2; exit 1; }
          [[ $RELEASE_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "the tag '$RELEASE_TAG' is not vX.Y.Z" >&2; exit 1; }
          tag_commit=$(gh api "repos/AndreBaltazar8/ablac/commits/refs/tags/$RELEASE_TAG" --jq .sha) || exit 1
          status=$(gh api "repos/AndreBaltazar8/ablac/compare/$GITHUB_SHA...$tag_commit" --jq .status) || exit 1
          [[ $status == identical || $status == behind ]] || { echo "the tag $RELEASE_TAG ($tag_commit) is not in the history of master's $GITHUB_SHA ($status)" >&2; exit 1; }
STEP
)
if [[ ${1:-} == --controls ]]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/workflow-security.XXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    # A workflow with every slot at its good value; a control changes one slot.
    pin=d23441a48e516b6c34aea4fa41551a30e30af803
    workflow() { # trigger permissions jobperms action ref persist envvalue runline runson
        printf 'name: t\non:\n  %s:\npermissions:\n%s\njobs:\n  j:\n%s    runs-on: %s\n    steps:\n      - uses: %s@%s\n        with:\n          persist-credentials: %s\n      - env:\n          X: %s\n        run: %s\n' \
            "$1" "$2" "$3" "$9" "$4" "$5" "$6" "$7" "$8"
    }
    good_args=(workflow_dispatch '  contents: read' '' actions/checkout "$pin" false '${{ inputs.x }}' 'echo "$X"' ubuntu-24.04)
    control() { # name expected-message-fragment (or OK) slot=value...
        local name=$1 expected=$2 args=("${good_args[@]}") assignment
        shift 2
        for assignment in "$@"; do args[${assignment%%=*}]=${assignment#*=}; done
        rm -rf "$work/w"; mkdir "$work/w"
        workflow "${args[@]}" > "$work/w/t.yml"
        if "$0" "$work/w" > "$work/out" 2>&1; then
            [[ $expected == OK ]] && return 0
            echo "workflow security control '$name': accepted" >&2; exit 1
        fi
        [[ $expected != OK ]] || { cat "$work/out" >&2; echo "workflow security: the control workflow is refused" >&2; exit 1; }
        grep -q -- "$expected" "$work/out" || { cat "$work/out" >&2; echo "workflow security control '$name': wrong refusal" >&2; exit 1; }
    }
    control good OK
    control pull_request_target 'trigger' 0=pull_request_target
    control workflow_run 'trigger' 0=workflow_run
    control no-permissions 'top-level permissions' 1='  actions: read'
    control broad-permissions 'top-level permissions' 1='  contents: write'
    control job-write 'write permission outside release.yml' '2=    permissions:
      packages: write
'
    control unpinned 'not pinned' 4=v6
    control short-pin 'not pinned' 4=d23441a48e516b6c34aea4fa41551a30e3af803
    control third-party 'not in the allow list' 3=evil/action
    control persist 'persist-credentials' 5=true
    control secret 'secrets used' '6=${{ secrets.TOKEN }}'
    control injection 'untrusted expression' '7=echo ${{ inputs.x }}'
    control event-injection 'untrusted expression' '7=echo ${{ github.event.pull_request.title }}'
    control self-hosted 'self-hosted' 8=self-hosted
    cp_dir=$work/direct; rm -rf "$cp_dir"; mkdir "$cp_dir"
    workflow workflow_dispatch '  contents: read' '' cachix/install-nix-action "$pin" false '${{ inputs.x }}' 'echo "$X"' ubuntu-24.04 > "$cp_dir/windows-x64-toolchain.yml"
    if "$0" "$cp_dir" > "$work/out" 2>&1; then echo "workflow security control 'direct nix action': accepted" >&2; exit 1; fi
    grep -q 'used directly' "$work/out" || { cat "$work/out" >&2; echo "workflow security control 'direct nix action': wrong refusal" >&2; exit 1; }
    rm -rf "$work/w"; mkdir "$work/w"
    printf 'name: r\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  compiler:\n    permissions:\n      contents: write\n    runs-on: ubuntu-24.04\n    steps:\n      - uses: actions/checkout@%s\n        with:\n          persist-credentials: false\n' "$pin" > "$work/w/release.yml"
    if "$0" "$work/w" > "$work/out" 2>&1; then echo "workflow security control 'compiler write': accepted" >&2; exit 1; fi
    grep -q 'only the bridge and publish jobs' "$work/out" || { cat "$work/out" >&2; echo "workflow security control 'compiler write': wrong refusal" >&2; exit 1; }
    printf 'name: r\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  publish:\n    runs-on: ubuntu-24.04\n    steps:\n      - env:\n          SOURCE_REF: ${{ inputs.source_ref }}\n        run: test -z "$SOURCE_REF"\n      - uses: actions/download-artifact@%s\n        with:\n          merge-multiple: true\n' "$pin" > "$work/w/release.yml"
    if "$0" "$work/w" > "$work/out" 2>&1; then echo "workflow security control 'merge-multiple': accepted" >&2; exit 1; fi
    grep -q 'merge-multiple hides' "$work/out" || { cat "$work/out" >&2; echo "workflow security control 'merge-multiple': wrong refusal" >&2; exit 1; }
    # The release environment rule (6b): one job names release-signing; its first step is the check, exactly; the key reaches one
    # of its steps; it checks out github.sha alone; nothing changes how the check runs.
    signing_job() { # job-name environment-line(s) first-step
        printf '  %s:\n    runs-on: ubuntu-24.04\n%s    steps:\n' "$1" "$2"
        [[ -z $3 ]] || printf '%s\n' "$3"
        printf '%s\n' '      - env:' '          SOURCE_REF: ${{ inputs.source_ref }}' '        run: test -z "$SOURCE_REF"' \
            "      - uses: actions/checkout@$pin" '        with:' '          ref: ${{ github.sha }}' '          path: signer' '          persist-credentials: false' \
            '      - env:' '          ABLA_RELEASE_SIGNING_KEY: ${{ secrets.ABLA_RELEASE_SIGNING_KEY }}' '        run: test -n "$ABLA_RELEASE_SIGNING_KEY"'
    }
    release_workflow() { # environment-line(s) first-step
        printf 'name: r\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n'
        signing_job sign "$1" "$2"
    }
    signing='    environment: release-signing
'
    release_refused() { # name expected-fragment (the workflow is on standard input)
        rm -rf "$work/w"; mkdir "$work/w"; cat > "$work/w/release.yml"
        if "$0" "$work/w" > "$work/out" 2>&1; then echo "workflow security control '$1': accepted" >&2; exit 1; fi
        grep -q -- "$2" "$work/out" || { cat "$work/out" >&2; echo "workflow security control '$1': wrong refusal" >&2; exit 1; }
    }
    # A line added to the check step, right after its first line.
    in_check() { awk -v line="$1" '{ print } /^      - name: Refuse any workflow but master/ { print line }'; }
    rm -rf "$work/w"; mkdir "$work/w"; release_workflow "$signing" "$signing_check_step" > "$work/w/release.yml"
    "$0" "$work/w" > "$work/out" 2>&1 || { cat "$work/out" >&2; echo "workflow security: release.yml with the environment is refused" >&2; exit 1; }
    release_workflow '' "$signing_check_step" | release_refused 'release environment' 'without environment: release-signing'
    # The old environment, which a rerun of an older run names, no longer guards the key.
    release_workflow '    environment: release
' "$signing_check_step" | release_refused 'release environment, not release-signing' 'without environment: release-signing'
    release_workflow "$signing" '' | release_refused 'no check' 'does not start with the check'
    # The check, but not first; against another branch; or a check that cannot fail (the text the old rule searched for is all there).
    release_workflow "$signing" '' | STEP=$signing_check_step awk '/^      - uses: actions\/checkout@/ { print ENVIRON["STEP"] } { print }' |
        release_refused 'check not first' 'does not start with the check'
    edit() { # from to: $edited is the check step with its first `from` replaced by `to` (the control fails if `from` is not there)
        [[ $signing_check_step == *"$1"* ]] || { echo "workflow security control: '$1' is not in the check step" >&2; exit 1; }
        edited=${signing_check_step/"$1"/"$2"}
    }
    edit 'refs/heads/master" ||' 'refs/heads/main" ||'
    release_workflow "$signing" "$edited" | release_refused 'check of another branch' 'does not start with the check'
    edit 'not $WORKFLOW_REF" >&2; exit 1; }' 'not $WORKFLOW_REF" >&2; }'
    release_workflow "$signing" "$edited" | release_refused 'check that cannot fail' 'does not start with the check'
    edit '[[ $status == identical || $status == behind ]]' '[[ -n $status ]]'
    release_workflow "$signing" "$edited" | release_refused 'tag check that takes any tag' 'does not start with the check'
    release_workflow "$signing" "$signing_check_step" | in_check '        if: false' | release_refused 'if: on the check' "check step has if:"
    release_workflow "$signing" "$signing_check_step" | in_check '        continue-on-error: true' | release_refused 'continue-on-error on the check' "check step has continue-on-error:"
    release_workflow "$signing" "$signing_check_step" | in_check '        shell: sh -c true {0}' | release_refused 'shell: on the check' "check step has shell:"
    release_workflow "$signing$(printf '    defaults:\n      run:\n        shell: sh -c true {0}\n')
" "$signing_check_step" | release_refused 'a default shell' 'defaults: in release.yml'
    release_workflow "$signing    continue-on-error: true
" "$signing_check_step" | release_refused 'continue-on-error on the job' '(environment: release-signing) has continue-on-error'
    # A second job that names the environment, either spelling.
    { release_workflow "$signing" "$signing_check_step"; signing_job other "$signing" "$signing_check_step"; } | release_refused 'a second release-signing job' 'only one job may'
    { release_workflow "$signing" "$signing_check_step"; signing_job other '    environment:
      name: release-signing
' "$signing_check_step"; } | release_refused 'a second release-signing job, as a mapping' 'only one job may'
    # The key in two steps, or in the whole job's environment; a checkout of the tag in the signing job.
    release_workflow "$signing" "$signing_check_step" | awk '{ print } /^        run: test -z "\$SOURCE_REF"/ { print "      - env:\n          K: ${{ secrets.ABLA_RELEASE_SIGNING_KEY }}\n        run: true" }' |
        release_refused 'the key in two steps' 'to 2 steps'
    release_workflow "$signing    env:
      ABLA_RELEASE_SIGNING_KEY: \${{ secrets.ABLA_RELEASE_SIGNING_KEY }}
" "$signing_check_step" | release_refused 'the key for the whole job' 'to the whole job'
    release_workflow "$signing" "$signing_check_step" | sed 's/ref: \${{ github.sha }}/ref: ${{ inputs.tag }}/' | release_refused "the tag's tree in the signing job" 'checks out another tree'
    rm -rf "$work/w"; mkdir "$work/w"; workflow "${good_args[@]}" | sed 's/^    runs-on:/    environment: release-signing\n    runs-on:/' > "$work/w/t.yml"
    if "$0" "$work/w" > "$work/out" 2>&1; then echo "workflow security control 'release-signing elsewhere': accepted" >&2; exit 1; fi
    grep -q 'release-signing outside release.yml' "$work/out" || { cat "$work/out" >&2; echo "workflow security control 'release-signing elsewhere': wrong refusal" >&2; exit 1; }
    release_workflow "$signing" "$signing_check_step" | sed 's/run: test -z "$SOURCE_REF"/run: true/' | release_refused 'source_ref' 'do not refuse source_ref'
    # The compiler job lives in release-compiler.yml (called once per platform): the same rule there.
    rm -rf "$work/w"; mkdir "$work/w"
    printf 'name: r\non:\n  workflow_call:\npermissions:\n  contents: read\njobs:\n  compiler:\n    runs-on: ubuntu-24.04\n    steps:\n      - env:\n          SOURCE_REF: ${{ inputs.source_ref }}\n        run: true\n      - uses: actions/checkout@%s\n        with:\n          persist-credentials: false\n' "$pin" > "$work/w/release-compiler.yml"
    if "$0" "$work/w" > "$work/out" 2>&1; then echo "workflow security control 'release-compiler source_ref': accepted" >&2; exit 1; fi
    grep -q 'release-compiler.yml: job(s) compiler *do not refuse source_ref' "$work/out" || { cat "$work/out" >&2; echo "workflow security control 'release-compiler source_ref': wrong refusal" >&2; exit 1; }
    sed -i 's/run: true/run: test -z "$SOURCE_REF"/' "$work/w/release-compiler.yml"
    "$0" "$work/w" > "$work/out" 2>&1 || { cat "$work/out" >&2; echo "workflow security: a release-compiler.yml that refuses source_ref is refused" >&2; exit 1; }
    cp "$work/w/release-compiler.yml" "$work/linux-one.yml"
    # release-linux.yml: every job, whatever its name. One that refuses source_ref doesn't speak for the next.
    rm -rf "$work/w"; mkdir "$work/w"
    sed -e 's/^  compiler:/  checks:/' "$work/linux-one.yml" > "$work/w/release-linux.yml"
    sed -n '/^  compiler:/,$p' "$work/linux-one.yml" | sed -e 's/^  compiler:/  package:/' -e 's/run: test -z .*/run: true/' >> "$work/w/release-linux.yml"
    if "$0" "$work/w" > "$work/out" 2>&1; then echo "workflow security control 'release-linux source_ref': accepted" >&2; exit 1; fi
    grep -q 'release-linux.yml: job(s) package *do not refuse source_ref' "$work/out" || { cat "$work/out" >&2; echo "workflow security control 'release-linux source_ref': wrong refusal" >&2; exit 1; }
    sed -i 's/run: true/run: test -z "$SOURCE_REF"/' "$work/w/release-linux.yml"
    "$0" "$work/w" > "$work/out" 2>&1 || { cat "$work/out" >&2; echo "workflow security: a release-linux.yml whose jobs refuse source_ref is refused" >&2; exit 1; }
    # Rule 12: the jobs after prepare carry an explicit if with !cancelled(), !failure() and their needs' results (checked through
    # sign to a publish that needs it). source_job is a job whose first step refuses source_ref (rule 9).
    source_job() { # name needs-line if-line
        printf '  %s:\n%s%s    runs-on: ubuntu-24.04\n    steps:\n      - env:\n          SOURCE_REF: ${{ inputs.source_ref }}\n        run: test -z "$SOURCE_REF"\n' "$1" "$2" "$3"
    }
    sign_if="    if: \${{ !cancelled() && !failure() && needs.prepare.result == 'success' }}"
    after_prepare() { # sign's if-line, then the publish job (or nothing)
        release_workflow "$signing" "$signing_check_step" | awk -v cond="$1" '{ print } /^  sign:$/ { print "    needs: prepare"; if (cond != "") print cond }'
        source_job prepare '' ''
        [[ -z ${2:-} ]] || printf '%s' "$2"
    }
    rm -rf "$work/w"; mkdir "$work/w"; after_prepare "$sign_if" "$(source_job publish '    needs: sign
' "    if: \${{ !cancelled() && !failure() && needs.sign.result == 'success' }}
")" > "$work/w/release.yml"
    "$0" "$work/w" > "$work/out" 2>&1 || { cat "$work/out" >&2; echo "workflow security: sign and publish with their ifs after prepare are refused" >&2; exit 1; }
    after_prepare '' | release_refused 'sign after prepare without an if' "job sign comes after prepare and its if: lacks !cancelled() !failure() needs.prepare.result"
    after_prepare "    if: \${{ !cancelled() && !failure() }}" | release_refused "sign's if without prepare's result" "job sign comes after prepare and its if: lacks needs.prepare.result"
    after_prepare "$sign_if" "$(source_job publish '    needs: [sign]
' '')" | release_refused 'publish after sign without an if' "job publish comes after prepare and its if: lacks !cancelled() !failure() needs.sign.result"
    # (3f's review) A block-list needs: (the job is still found after prepare, and refused for the form), an if: over several
    # lines, and terms joined by || or hidden in a negated group, each with every required text present.
    after_prepare "$sign_if" "$(source_job publish '    needs:
      - sign
' '')" | release_refused 'publish with a block-list needs and no if' "job publish comes after prepare and has a block-list needs:"
    after_prepare "    if: >-
      \${{ !cancelled() && !failure() && needs.prepare.result == 'success' }}" | release_refused "sign's if over several lines" "job sign comes after prepare and has an if: over several lines"
    after_prepare "    if: \${{ !cancelled() && !failure() || needs.prepare.result == 'success' }}" | release_refused "sign's if with ||" "job sign comes after prepare and its if: has ||"
    after_prepare "    if: \${{ !(!cancelled() && !failure() && needs.prepare.result == 'success') }}" | release_refused "sign's terms in a negated group" "job sign comes after prepare and its if: lacks !cancelled() needs.prepare.result"
    release_route() {
        local name=$1 windows=$2 arm64=$3 ancestor=$4 route syntax literal
        local operators='^[[:space:]()&|=!]+$'
        route=$(awk -v name="$name" '
            $0 == "  " name ":" { job=1; next }
            job && /^    if:/ { sub(/^    if: \$\{\{ /, ""); sub(/ \}\}$/, ""); print; exit }
            job && /^  [^ ]/ { exit }
        ' "$root/.github/workflows/release.yml")
        # GitHub inserts success() when the predicate has no status function.
        if [[ $route != *'cancelled()'* && $route != *'failure()'* && $ancestor != success ]]; then
            return 1
        fi
        route=${route//inputs.windows_arm64/"'$arm64'"}
        route=${route//inputs.windows/"'$windows'"}
        route=${route//'!cancelled()'/"('$ancestor' != 'cancelled')"}
        route=${route//'!failure()'/"('$ancestor' != 'failure')"}
        # Only known literals and comparison/boolean operators can reach eval.
        syntax=$route
        for literal in off with only fixpoint skipped success cancelled failure; do
            syntax=${syntax//\'$literal\'/}
        done
        [[ $syntax =~ $operators ]] && eval "[[ $route ]]"
    }
    if ! release_route windows-arm64 with fixpoint success; then
        echo 'workflow control: windows_arm64=fixpoint did not select windows-arm64' >&2
        exit 1
    fi
    if ! release_route static-suite with with skipped; then
        echo 'workflow control: a skipped bridge suppressed the static suite for a full release' >&2
        exit 1
    fi
    for job in compiler-linux compiler-macos; do
        if ! release_route "$job" with with skipped; then
            echo "workflow control: a skipped bridge suppressed $job for a full release" >&2
            exit 1
        fi
        if release_route "$job" only with success; then
            echo "workflow control: windows=only selected $job" >&2
            exit 1
        fi
    done
    echo 'workflow controls: security rules and release routing passed'
    exit 0
fi
dir=${1:-$root/.github/workflows}
allowed_third_party='^(cachix/install-nix-action)$'
failed=0
fail() { printf 'workflow security: %s\n' "$*" >&2; failed=1; }

shopt -s nullglob
files=("$dir"/*.yml)
((${#files[@]})) || { echo "workflow security: no workflows in $dir" >&2; exit 1; }
for file in "${files[@]}"; do
    name=$(basename "$file")
    # 1. dangerous triggers
    if grep -n -E '^[[:space:]]*(pull_request_target|workflow_run|issue_comment|pull_request_review|pull_request_review_comment)[[:space:]]*:' "$file" > /dev/null; then
        fail "$name: a trigger that runs with secrets on untrusted input (pull_request_target, workflow_run, issue_comment, pull_request_review)"
    fi
    # 2. top-level permissions: contents: read only
    top=$(awk '/^permissions:/ { p = 1; next } p && /^  [a-z-]+:/ { gsub(/^ +/, ""); print; next } p { exit }' "$file")
    [[ $top == 'contents: read' ]] || fail "$name: the top-level permissions must be exactly 'contents: read' (found: ${top:-none})"
    # 3. write grants
    writes=$(grep -n -E '^[[:space:]]+[a-z-]+:[[:space:]]*write[[:space:]]*$' "$file" || true)
    if [[ -n $writes ]]; then
        if [[ $name != release.yml ]]; then
            fail "$name: a write permission outside release.yml: $(tr '\n' ' ' <<< "$writes")"
        else
            bad=$(grep -v -E '(contents|id-token|attestations):[[:space:]]*write' <<< "$writes" || true)
            [[ -z $bad ]] || fail "$name: a write permission other than contents, id-token, attestations: $bad"
            wide=$(awk '
                /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { job = $1; sub(/:$/, "", job); next }
                /^      [a-z-]+:[[:space:]]*write[[:space:]]*$/ { if (job != "bridge" && job != "publish") printf "%s ", job }
            ' "$file")
            [[ -z $wide ]] || fail "$name: job(s) $wide hold a write permission (only the bridge and publish jobs may)"
        fi
    fi
    # 4. pinned actions
    while IFS= read -r line; do
        use=${line#*uses:}
        use=$(sed 's/^[[:space:]]*//; s/[[:space:]]*#.*$//' <<< "$use")
        [[ $use == ./* ]] && continue
        repo=${use%%@*}
        ref=${use#*@}
        if [[ ! $ref =~ ^[0-9a-f]{40}$ ]]; then
            fail "$name: '$use' is not pinned to a full 40-hex commit"
        fi
        if [[ $repo != actions/* && ! $repo =~ $allowed_third_party ]]; then
            fail "$name: third-party action $repo is not in the allow list"
        fi
    done < <(grep -E '^[[:space:]]*-?[[:space:]]*uses:' "$file" || true)
    # 5. checkout without persisted credentials
    checkouts=$(grep -c 'uses: actions/checkout@' "$file" || true)
    persisted=$(grep -c 'persist-credentials: false' "$file" || true)
    ((checkouts == persisted)) || fail "$name: $checkouts actions/checkout steps but $persisted persist-credentials: false"
    # 6. secrets
    if grep -n 'secrets\.' "$file" > /dev/null; then
        uses=$(grep -o 'secrets\.[A-Za-z_]*' "$file" | sort -u | tr '\n' ' ')
        if [[ $name != release.yml || $uses != 'secrets.ABLA_RELEASE_SIGNING_KEY ' ]]; then
            fail "$name: secrets used: $uses (only release.yml may use secrets.ABLA_RELEASE_SIGNING_KEY)"
        fi
    fi
    # 6b. the signing key is only reachable through the `release-signing` environment (master-only, with a required reviewer), named by
    # release.yml alone, in a job whose first step checks that the run is master's release.yml (an older copy of the workflow, which a rerun
    # uses, names `release`, which holds no key)
    if [[ $name != release.yml ]] && grep -n -E '^[[:space:]]+[^#]*release-signing([^.a-z-]|$)' "$file" > /dev/null; then
        fail "$name: environment: release-signing outside release.yml (only release.yml's signing job may name it)"
    fi
    if [[ $name == release.yml ]]; then
        unguarded=$(awk '
            /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { job = $1; next }
            /^    environment:[[:space:]]*release-signing[[:space:]]*$/ { guarded[job] = 1 }
            /secrets\.ABLA_RELEASE_SIGNING_KEY/ { used[job] = 1 }
            END { for (j in used) if (!(j in guarded)) printf "%s ", j }
        ' "$file")
        [[ -z $unguarded ]] || fail "$name: job(s) $unguarded read secrets.ABLA_RELEASE_SIGNING_KEY without environment: release-signing"
        # (Any spelling: environment: release-signing, or a mapping whose name is it; not release-signing.pub or -keys, nor a comment.)
        signing_jobs=$(awk '
            /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { job = $1; sub(/:$/, "", job); next }
            /^[[:space:]]+[^#]*release-signing([^.a-z-]|$)/ { if (!(job in named)) printf "%s ", job; named[job] = 1 }
        ' "$file")
        read -r -a signing_list <<< "$signing_jobs"
        ((${#signing_list[@]} <= 1)) || fail "$name: job(s) $signing_jobs name environment: release-signing (only one job may)"
        # Nothing may change how the check step runs: no defaults (a shell for every step) in the file.
        if grep -n -E '^[[:space:]]*defaults:' "$file" > /dev/null; then
            fail "$name: defaults: in release.yml (a default shell would change how the signing job's check runs)"
        fi
        for job in "${signing_list[@]}"; do
            body=$(awk -v want="$job" '
                /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { current = $1; sub(/:$/, "", current); next }
                /^[^ ]/ { current = "" }
                current == want { print }
            ' "$file")
            if grep -n -E '^    continue-on-error:' <<< "$body" > /dev/null; then
                fail "$name: job $job (environment: release-signing) has continue-on-error"
            fi
            # The key reaches one step only, and the job runs no script of the tag's tree: it checks out github.sha alone.
            key_steps=$(awk '/^      - / { step++ } /secrets\.ABLA_RELEASE_SIGNING_KEY/ { seen[step + 0] = 1 } END { n = 0; for (s in seen) n++; print ((0 in seen) ? "job" : n) }' <<< "$body")
            [[ $key_steps != job ]] || fail "$name: job $job gives secrets.ABLA_RELEASE_SIGNING_KEY to the whole job (one step may hold it)"
            [[ $key_steps == job ]] || ((key_steps <= 1)) || fail "$name: job $job gives secrets.ABLA_RELEASE_SIGNING_KEY to $key_steps steps (one step may hold it)"
            refs=$(grep -E '^          ref:' <<< "$body" | grep -v -x -F '          ref: ${{ github.sha }}' || true)
            [[ -z $refs ]] || fail "$name: job $job checks out another tree than master's (github.sha): $(tr '\n' ' ' <<< "$refs")"
            # Its first step is the check, exactly as below (parsed: its keys, and its text).
            first=$(awk '
                /^    steps:/ { steps = 1; next }
                steps && /^    [a-z-]+:/ { steps = 0 }
                steps && /^      - / { step++ }
                steps && step == 1 && !/^[[:space:]]*#/ { print }
            ' <<< "$body")
            for key in if continue-on-error shell; do
                if grep -n -E "^(      - |        )$key:" <<< "$first" > /dev/null; then
                    fail "$name: job $job's check step has $key: (the check must always run, and fail the job when it fails)"
                fi
            done
            [[ $first == "$signing_check_step" ]] || fail "$name: job $job (environment: release-signing) does not start with the check of github.workflow_ref and the tag's place in master's history, exactly as tools/test-workflow-security.sh holds it"
        done
    fi
    # 9. a published release is built from its tag, never from source_ref (the build jobs run the checked-out tree's scripts)
    # (release-compiler.yml is release.yml's compiler job, called once per platform; release-linux.yml builds and checks assets in every job.)
    if [[ $name == release.yml || $name == release-compiler.yml || $name == release-linux.yml ]]; then
        unchecked=$(awk -v every="$([[ $name != release-linux.yml ]] || echo 1)" '
            /^jobs:/ { in_jobs = 1; next }
            !in_jobs { next }
            /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { job = $1; sub(/:$/, "", job); seen[job] = 1; next }
            /test -z "\$SOURCE_REF"|-n "\$SOURCE_REF"/ { checked[job] = 1 }
            END { if (every) { for (job in seen) if (!(job in checked)) printf "%s ", job; exit }
                  n = split("compiler wasm-opt prepare sign publish", want, " "); for (i = 1; i <= n; i++) if ((want[i] in seen) && !(want[i] in checked)) printf "%s ", want[i] }
        ' "$file")
        [[ -z $unchecked ]] || fail "$name: job(s) $unchecked do not refuse source_ref with publish_release on"
    fi
    # 12. every job of release.yml that comes after prepare (needs it, directly or through another job) has an `if:` with
    # !cancelled(), !failure() and needs.<job>.result == 'success' for each job it needs: without one GitHub inserts success(),
    # which needs every job up the chain to have succeeded, and the optional bridge job (skipped without bridge_release) is up
    # the chain through the compilers, so sign and publish were skipped in every v0.2.81 run that prepared a release.
    if [[ $name == release.yml ]]; then
        job_lines=$(awk '
            # (A block-list needs: is read too, so the graph is right, and noted, as is an if: over several lines: the rule
            # reads one-line forms only, so the jobs after prepare must use them.)
            function flush() { if (job != "") print job "\037" needs "\037" cond "\037" form }
            /^jobs:/ { in_jobs = 1; next }
            in_jobs && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { flush(); job = $1; sub(/:$/, "", job); needs = ""; cond = ""; form = ""; block = 0; next }
            in_jobs && job != "" && block && /^      - / { v = $0; sub(/^      - /, "", v); gsub(/[[:space:]]/, "", v); needs = needs (needs == "" ? "" : ",") v; next }
            in_jobs && job != "" && /^    [^ ]/ { block = 0 }
            in_jobs && job != "" && /^    needs:/ {
                v = $0; sub(/^    needs:[[:space:]]*/, "", v); sub(/[[:space:]]*#.*$/, "", v)
                if (v == "") { block = 1; form = form " a block-list needs:"; next }
                gsub(/[][[:space:]]/, "", v); needs = v; next
            }
            in_jobs && job != "" && /^    if:/ {
                v = $0; sub(/^    if:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v)
                if (v == "" || v ~ /^[|>]/) form = form " an if: over several lines"
                cond = v; next
            }
            /^[^ ]/ && in_jobs { flush(); job = ""; in_jobs = 0 }
            END { flush() }
        ' "$file")
        declare -A job_needs=() job_if=() job_form=()
        while IFS=$'\037' read -r job needs cond form; do
            [[ -n $job ]] || continue
            job_needs[$job]=$needs; job_if[$job]=$cond; job_form[$job]=$form
        done <<< "$job_lines"
        # The jobs after prepare: a fixpoint over `needs`.
        declare -A after=()
        grown=1
        while ((grown)); do
            grown=0
            for job in "${!job_needs[@]}"; do
                [[ -z ${after[$job]:-} ]] || continue
                IFS=',' read -r -a direct <<< "${job_needs[$job]}"
                for need in "${direct[@]}"; do
                    if [[ $need == prepare || -n ${after[$need]:-} ]]; then after[$job]=1; grown=1; break; fi
                done
            done
        done
        for job in "${!after[@]}"; do
            if [[ -n ${job_form[$job]} ]]; then
                fail "$name: job $job comes after prepare and has${job_form[$job]} (write needs: and if: on one line each, so this rule reads them)"
                continue
            fi
            # The if: is one ${{ }} of terms joined by && (a term is compared whole: `a || b` or `!(a && b)` is no term).
            cond=${job_if[$job]}
            inner=
            [[ $cond =~ ^\$\{\{[[:space:]]*(.*[^[:space:]])[[:space:]]*\}\}$ ]] && inner=${BASH_REMATCH[1]}
            if [[ $inner == *'||'* ]]; then
                fail "$name: job $job comes after prepare and its if: has || (only terms joined by && are read: $cond)"
                continue
            fi
            declare -A terms=()
            while IFS= read -r term; do
                term=${term#"${term%%[![:space:]]*}"}; term=${term%"${term##*[![:space:]]}"}
                [[ -z $term ]] || terms[$term]=1
            done < <(printf '%s\n' "${inner//&&/$'\n'}")
            missing=
            [[ -n ${terms['!cancelled()']:-} ]] || missing+=' !cancelled()'
            [[ -n ${terms['!failure()']:-} ]] || missing+=' !failure()'
            IFS=',' read -r -a direct <<< "${job_needs[$job]}"
            for need in "${direct[@]}"; do
                [[ -n ${terms["needs.$need.result == 'success'"]:-} ]] || missing+=" needs.$need.result == 'success'"
            done
            unset terms
            [[ -z $missing ]] || fail "$name: job $job comes after prepare and its if: lacks$missing (without them GitHub's implicit success() skips it whenever an optional job up the chain, such as bridge, is skipped)"
        done
        unset job_needs job_if job_form after
    fi
    # 11. no merge-multiple in release.yml
    if [[ $name == release.yml || $name == release-compiler.yml || $name == release-linux.yml ]] && grep -n -E '^[[:space:]]+merge-multiple:' "$file" > /dev/null; then
        fail "$name: merge-multiple hides a file name that two artifacts share"
    fi
    # 10. the workflows that build release assets install Nix through the hash-pinned local action
    case $name in
        release.yml|release-compiler.yml|release-linux.yml|static-suite.yml|windows-x64-toolchain.yml|windows-arm64-toolchain.yml)
            if grep -n 'uses:[[:space:]]*cachix/install-nix-action' "$file" > /dev/null; then
                fail "$name: cachix/install-nix-action used directly; use ./.github/actions/install-nix (the Nix installer is hash-pinned there)"
            fi ;;
    esac
    # 7. untrusted expressions inside run scripts
    injected=$(awk '
        function indent(s) { match(s, /^ */); return RLENGTH }
        {
            line = $0
            if (inrun) {
                if (line ~ /^[[:space:]]*$/ || indent(line) > keyindent) {
                    if (line ~ /\$\{\{[^}]*(inputs\.|github\.event\.|github\.head_ref)/) printf "%d: %s\n", NR, line
                    next
                }
                inrun = 0
            }
            if (match(line, /^[[:space:]]*(- )?run:[[:space:]]*/)) {
                rest = substr(line, RLENGTH + 1)
                key = line; sub(/run:.*$/, "", key); keyindent = length(key)
                if (rest ~ /^[|>][-+]?$/) { inrun = 1 }
                else if (rest ~ /\$\{\{[^}]*(inputs\.|github\.event\.|github\.head_ref)/) printf "%d: %s\n", NR, line
            }
        }' "$file")
    [[ -z $injected ]] || fail "$name: an untrusted expression inside a run script (use env:): $(tr '\n' ' ' <<< "$injected")"
    # 8. caches and runners
    if grep -n -E 'uses:[[:space:]]*actions/cache|^[[:space:]]*cache:[[:space:]]|runs-on:[[:space:]]*(\[?[[:space:]]*)?self-hosted' "$file" > /dev/null; then
        fail "$name: a cache or a self-hosted runner"
    fi
done
if [[ $dir == "$root/.github/workflows" ]]; then
    for action in "$root"/.github/actions/*/action.yml; do
        [[ -f $action ]] || continue
        while IFS= read -r line; do
            use=$(sed 's/^.*uses:[[:space:]]*//; s/[[:space:]]*#.*$//' <<< "$line")
            [[ $use == ./* ]] && continue
            repo=${use%%@*}; ref=${use#*@}
            [[ $ref =~ ^[0-9a-f]{40}$ ]] || fail "${action#"$root"/}: '$use' is not pinned to a full 40-hex commit"
            [[ $repo =~ $allowed_third_party || $repo == actions/* ]] || fail "${action#"$root"/}: third-party action $repo is not in the allow list"
        done < <(grep -E '^[[:space:]]*-?[[:space:]]*uses:' "$action" || true)
    done
    nix_action=$root/.github/actions/install-nix/action.yml
    if [[ -f $nix_action ]]; then
        grep -E 'echo "[0-9a-f]{64}  \$installer" \| sha256sum -c -' "$nix_action" > /dev/null || fail "install-nix: the installer is not checked against a pinned sha256"
        grep -F 'install_url: file://' "$nix_action" > /dev/null || fail "install-nix: the checked installer is not the one the action runs (install_url)"
    else
        fail "install-nix: .github/actions/install-nix/action.yml is missing"
    fi
fi
((failed == 0)) || exit 1
printf 'workflow security: %d workflows: no dangerous trigger, least-privilege permissions, pinned actions, no injected inputs, no cache or self-hosted runner\n' "${#files[@]}"
