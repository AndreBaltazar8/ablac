#!/usr/bin/env bash
set -euo pipefail

# A document of more than 1 MiB in a document/open is taken (the request's own size limit was the standard one, 1 MiB for a string, and the
# edit was refused as a parse error with no id, so the editor went on with answers for the text before it), and a request that does not
# parse is answered with the reason.
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
if [[ $compiler != /* ]]; then
    compiler="$project_root/$compiler"
fi
uri=file:///tmp/abla-analysis-large.ab
filler=$(head -c 2000000 /dev/zero | tr '\0' 'a')

responses=$(
    {
        echo '{"schema":1,"id":1,"method":"initialize","params":{"workspaceRoots":[],"clientName":"analysis-test","clientVersion":"1","analysisMode":"graph-v2"}}'
        echo "{\"schema\":1,\"id\":2,\"method\":\"document/open\",\"params\":{\"uri\":\"$uri\",\"version\":1,\"text\":\"// $filler\\nfun main: int = 1\\n\"}}"
        echo '{"schema":1,"id":3,"method":"analyze","params":{"roots":["/tmp/abla-analysis-large.ab"],"fields":["symbols"]}}'
        echo '{"schema":1,"id":4,"method":'
        echo '{"schema":1,"id":5,"method":"shutdown","params":{}}'
    } | "$compiler" analyze --stdio
)

# The replies go to a file, not to a pipe: node aborted now and then (*** buffer overflow detected ***, exit 134) reading them from a pipe
# while the suite ran its tests side by side.
replies=$(mktemp)
trap 'rm -f "$replies"' EXIT
printf '%s\n' "$responses" > "$replies"
node -e '
const lines = require("node:fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
if (lines.length !== 5) throw new Error(`expected 5 responses, got ${lines.length}`);
if (lines[1].error) throw new Error(`a document of 2 MB was refused: ${lines[1].error.message}`);
const document = lines[2].result.documents.find((d) => d.uri === "file:///tmp/abla-analysis-large.ab");
if (!document || !document.symbols.some((s) => s.name === "main")) throw new Error("the large document was not analysed");
const bad = lines[3].error;
if (bad?.code !== "parse_error" || !/^invalid JSON request: ./.test(bad.message)) {
  throw new Error(`a request that does not parse is not answered with its reason: ${JSON.stringify(lines[3])}`);
}
' "$replies"
echo "analysis large request: ok"
