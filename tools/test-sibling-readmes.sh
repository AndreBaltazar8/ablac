#!/usr/bin/env bash
# Offline release companion to test-siblings.sh. Linux, Bash 4+, GNU tools, git,
# openssl (throwaway SAF-T signer). Only read committed objects, never check out,
# fetch, update refs or run a command in the user's project.
# Usage: tools/test-sibling-readmes.sh COMPILER [PROJECTS]   (JOBS=8)
set -euo pipefail

tools=$(cd "$(dirname "$0")" && pwd)
[[ $# == 1 || $# == 2 ]] || { head -5 "$0" >&2; exit 2; }
compiler=$(realpath "$(command -v "$1")")
[[ -x $compiler && -f $compiler ]] || { echo "No compiler: $1" >&2; exit 2; }
projects=${2:-$(dirname "$(dirname "$(git -C "$tools" rev-parse --path-format=absolute --git-common-dir)")")}
projects=$(cd "$projects" && pwd)
jobs=${JOBS:-8}
[[ $jobs =~ ^[1-9][0-9]*$ ]] || exit 2
data=$tools/sibling-readmes.txt
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
mkdir home cache git work results
export tools data tmp projects compiler
export HOME=$tmp/home XDG_CACHE_HOME=$tmp/cache ABLA_PACKAGE_CACHE=$tmp/cache/packages
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_GLOBAL=$tmp/config GIT_CONFIG_NOSYSTEM=1 GIT_NO_LAZY_FETCH=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_COUNT
git config --file "$GIT_CONFIG_GLOBAL" url."file://$tmp/git/".insteadOf https://github.com/AndreBaltazar8/
# ablac sets its own GIT_ALLOW_PROTOCOL. Keep unknown owners and other
# remote Git sources local too. Git prefers the longest matching prefix.
for scheme in https:// ssh:// git://; do
    git config --file "$GIT_CONFIG_GLOBAL" --add url."file://$tmp/unlisted/".insteadOf "$scheme"
done

# The inputs to package update are local, source-only Git snapshots. In
# particular never check out S3's fixtures. Resolve every head before building
# so cross-repo imports see the same version throughout the run.
stage() {
    local repo=$1 dir=$projects/$1 ref=origin/main sha src=$tmp/$1
    case $repo in abla-mvc|abla-site|tree-sitter-abla) ref=origin/master ;; esac
    if [[ ! -e $dir/.git ]]; then
        echo "SKIP $repo: missing repository" >"results/$repo"
        return
    fi
    sha=$(git -C "$dir" rev-parse --verify "$ref^{commit}")
    mkdir "$src"
    git -C "$dir" show "$sha:README.md" >"$src/readme"
    awk -v dir="$src" '
        /^ *```/ {
            if (inside) {if (/^ *```[[:space:]]*$/) {inside=0; dest=""}; next}
            inside=1
            if (/^ *```abla([[:space:]]|$)/) {
                dest=dir "/block" ++n;
                printf "%s", "" >dest
            }
            next
        }
        dest {print >dest}
        END {if (dest) exit 1; print n+0}
    ' "$src/readme" >"$src/count"
    echo "$repo ${sha:0:10} ($(cat "$src/count") blocks)"
    if [[ $(cat "$src/count") != 0 ]] && grep -q "^@@ $repo:" "$data"; then
        git -C "$dir" archive "$sha" src abla.toml | tar -xf - -C "$src"
        git -C "$src" init -q -b main
        git -C "$src" add -f src abla.toml
        git -C "$src" -c user.name=Release -c user.email=release@example.invalid commit -qm "$sha"
        ln -s "$src/.git" "git/$repo.git"
        case $repo in
            abla-pdf) git -C "$dir" show "$sha:tests/fixtures/DejaVuSans-Latin.ttf" >"$src/font" ;;
            abla-soap) git -C "$dir" show "$sha:tests/fixtures/shop.wsdl" >"$src/shop.wsdl" ;;
            abla-mvc) git -C "$dir" show "$sha:examples/showcase/controllers/client_counter_controller.ab" >"$src/controller" ;;
            abla-saft) git -C "$dir" show "$sha:examples/invoice.ab" |
                sed -n '/val address = SaftAddress/,/saftComputeTotals(lines))/p' >"$src/invoice" ;;
        esac
    fi
}

# Use fixtures only in this block's directory. No real credentials or servers.
fixtures() {
    case $key in
        abla-cli:1) args=(greet Ada) ;;
        abla-mcp:3)
            echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"audit","version":"1"}}}' >stdin ;;
        abla-mvc:3) cp -R "$src/src" .; mkdir controllers; cp "$src/controller" controllers/client_counter_controller.ab ;;
        abla-pdf:1) cp "$src/font" DejaVuSans.ttf ;;
        abla-saft:1|abla-saft:4) openssl genrsa -out key.pem 1024 ;;
        abla-saft:3) cp ../abla-saft:1/saft.xml . ;;
        abla-soap:1)
            # The example imports a generated client for a WSDL not distributed
            # with SOAP. Supply just its application-specific type signatures.
            cat >at_series.ab <<'AB'
import github("AndreBaltazar8/abla-soap")
class AtSeriesRegistarSerie(val serie: string, val tipoSerie: string, val classeDoc: string,
    val tipoDoc: string, val numInicialSeq: string, val dataInicioPrevUtiliz: string,
    val numCertSWFatur: int, val meioProcessamento: string)
class Info(val msgResultOper: string)
class Reply(val infoResultOper: Info)
class Answer(val registarSerieResp: Reply)
class AtSeriesSeriesWSPortBindingClient(val soap: SoapClient) {
    fun registarSerie(request: AtSeriesRegistarSerie): SoapCall<Answer> =
        soapCallFailed<Answer>(soapResponseFailed(0, "offline", "build only"))
}
AB
            ;;
        abla-soap:2) cp "$src/shop.wsdl" .; echo 'compileCapabilities = ["filesystem.read"]' >>abla.toml ;;
        abla-testrunner:1)
            mkdir tests
            echo '{"version":1,"tests":[{"name":"hello","steps":[{"command":"echo","args":["hello"]}]}]}' >tests/service.json ;;
        abla-xml:3) cp ../abla-xml:2/big.xml . ;;
        abla-xml:4)
            echo '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="rows" type="xs:string"/></xs:schema>' >saft.xsd
            echo '<rows/>' >saft.xml ;;
    esac
}

check() {
    local key=$1 block=$2 src=$tmp/${1%:*} hash mode
    local -a args=() flags=()
    mkdir "$tmp/work/$key"
    cd "$tmp/work/$key"
    hash=$(sha256sum "$block")
    mode=$(awk -v k="$key" -v h="${hash:0:16}" '$1=="@@" && $2==k && $3==h {print $4}' "$data")
    case $mode in
        run|build) ;;
        object) flags=(--emit object) ;;
        *) echo "$key ${hash:0:16} needs a new wrapper in $data"; return 1 ;;
    esac
    awk -v key="$key" -v invoice="$src/invoice" '
        NR==FNR {
            sub(/"path\/to\/abla-/, "\"../../abla-")
            if (/^import /) print
            else body=body $0 "\n"
            next
        }
        /^@@ / {active=$2==key; next}
        !active {next}
        /^@body$/ {printf "%s",body; count++; next}
        /^@invoice$/ {while ((getline line < invoice)>0) print line; next}
        {print}
        END {if (count != 1) exit 1}
    ' "$block" "$data" >main.ab
    echo 'entry = "main.ab"' >abla.toml
    : >stdin
    fixtures
    if grep -q '^import github(' main.ab; then
        case $repo in
            abla-mcp|abla-nats|abla-postgres|abla-redis|abla-s3)
                printf '[dependencyCompileCapabilities]\n%s = ["trusted.native"]\n' "$repo" >>abla.toml ;;
        esac
        "$compiler" package update --project .
    fi
    "$compiler" build --fast --offline "${flags[@]}" main.ab -o demo 2>diagnostics || { cat diagnostics; return 1; }
    cat diagnostics
    if grep -q '^warning\[' diagnostics; then return 1; fi
    if [[ $key == abla-blockchain:1 ]]; then
        # The complete sample also calls Horizon. Run only the local half.
        sed '/^import "abla\/http\/tls"/d; /val horizon =/,+1d' main.ab >address.ab
        "$compiler" build --fast --offline address.ab -o address
        timeout 15 ./address >out
        sed -n 's|.*// \(0x[0-9A-Fa-f]*\)$|\1|p' "$block" >expected
        test -s expected
        diff -u expected out
    fi
    if [[ $mode == run ]]; then
        timeout 15 env -i PATH="$PATH" HOME="$PWD" ./demo "${args[@]}" <stdin >out
        case $key in
            abla-mcp:3) grep -q '"name":"echo"' out ;;
            abla-pdf:1) diff -u <(echo 'São João: ação, coração, 100 €') out ;;
            abla-printers:1) grep -Ex 'Encoded [1-9][0-9]* bytes' out ;;
            abla-xml:1) diff -u <(echo 'Ana & Filhos') <(tail -1 out) ;;
        esac
    fi
}

run_repo() {
    local repo=$1 count i key log
    export repo
    [[ -f $tmp/$repo/count ]] || return 0
    count=$(cat "$tmp/$repo/count")
    for ((i=1;i<=count;i++)); do
        key=$repo:$i
        log=$tmp/$key.log
        if bash -euo pipefail -c 'check "$@"' _ "$key" "$tmp/$repo/block$i" >"$log" 2>&1; then
            echo "PASS $key" >"$tmp/results/$key"
        else
            echo "FAIL $key" >"$tmp/results/$key"
            cat "$tmp/results/$key" "$log" >&2
        fi
    done
    awk -v r="$repo" -v n="$count" '$1=="@@" {split($2,a,":"); if(a[1]==r && a[2]+0>n) print $2}' "$data" |
    while read -r key; do
        echo "FAIL $key missing README block, review wrapper" | tee "$tmp/results/$key" >&2
    done
}
export -f stage fixtures check run_repo
while read -r repo rest; do
    case $repo in
        ''|'#'*) continue ;;
        NovaKind|novakind|game-korrupt|abla-grad) reason='outside the permitted sibling set' ;;
        game-pandatrails) reason='owned by the game team' ;;
        abla-stripe) reason='key fixtures' ;;
        abla-one|abla-ui|abla-compare) reason='excluded from the audit for unowned checkout files' ;;
        *) echo "$repo" >>queue; continue ;;
    esac
    echo "SKIP $repo: $reason" >"results/$repo"
done <"$tools/siblings.txt"
touch queue
# shellcheck disable=SC2016 # The worker expands its positional argument.
xargs -r -n1 -P "$jobs" bash -euo pipefail -c 'stage "$1"' _ <queue
# shellcheck disable=SC2016 # The worker expands its positional argument.
xargs -r -n1 -P "$jobs" bash -euo pipefail -c 'run_repo "$1"' _ <queue
awk 'NR==FNR {
        if ($1=="@@") {mode[$2]=$4; split($2,a,":"); known[a[1]]++}
        next
    }
    /^PASS/ {passed++; if (mode[$2]=="run") ran++}
    /^FAIL/ {failed++; print}
    /^SKIP/ {repos++; print; sub(/:$/, "", $2); skipped+=known[$2]}
    END {
        printf "README blocks checked %d, failed %d, skipped %d, repositories skipped %d\n",passed+failed,failed,skipped,repos
        printf "Passed: %d run, %d build only\n",ran,passed-ran
        exit (failed || !passed)
    }' "$data" results/*
