#!/usr/bin/env bash
set -euo pipefail

# A document closed and opened again takes the new open whatever its version (an editor numbers the versions of a new open from the start),
# while an open document still refuses an older version.
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
if [[ $compiler != /* ]]; then
    compiler="$project_root/$compiler"
fi
uri=file:///tmp/abla-analysis-reopen.ab

responses=$(
    printf '%s\n' \
        '{"schema":1,"id":1,"method":"initialize","params":{"workspaceRoots":[],"clientName":"analysis-test","clientVersion":"1","analysisMode":"graph-v2"}}' \
        "{\"schema\":1,\"id\":2,\"method\":\"document/open\",\"params\":{\"uri\":\"$uri\",\"version\":5,\"text\":\"fun main: int = 1\\n\"}}" \
        "{\"schema\":1,\"id\":3,\"method\":\"document/change\",\"params\":{\"uri\":\"$uri\",\"version\":4,\"text\":\"fun older: int = 0\\n\"}}" \
        "{\"schema\":1,\"id\":4,\"method\":\"document/close\",\"params\":{\"uri\":\"$uri\"}}" \
        "{\"schema\":1,\"id\":5,\"method\":\"document/open\",\"params\":{\"uri\":\"$uri\",\"version\":1,\"text\":\"fun main: int = 2\\n\"}}" \
        '{"schema":1,"id":6,"method":"analyze","params":{"roots":["/tmp/abla-analysis-reopen.ab"]}}' \
        '{"schema":1,"id":7,"method":"shutdown","params":{}}' |
        "$compiler" analyze --stdio
)

printf '%s\n' "$responses" | node -e '
const lines = require("node:fs").readFileSync(0, "utf8").trim().split("\n").map(JSON.parse);
if (lines.length !== 7) throw new Error(`expected 7 responses, got ${lines.length}`);
if (lines[2].error?.code !== "stale_document") throw new Error("an older version of an open document was accepted");
if (lines[4].error) throw new Error(`a closed document opened again was refused: ${lines[4].error.code}`);
const document = lines[5].result.documents.find((d) => d.uri === "file:///tmp/abla-analysis-reopen.ab");
if (document?.version !== 1 || document.text !== "fun main: int = 2\n") {
  throw new Error("the document opened again is not the analysed one");
}
'
echo "analysis reopen: ok"
