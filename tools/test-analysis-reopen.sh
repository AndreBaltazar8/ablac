#!/usr/bin/env bash
set -euo pipefail

# A document closed and opened again takes the new open whatever its version (an editor numbers the versions of a new open from the start),
# while an open document still refuses an older version, and a change to a closed document is refused.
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
        "{\"schema\":1,\"id\":8,\"method\":\"document/close\",\"params\":{\"uri\":\"$uri\"}}" \
        "{\"schema\":1,\"id\":9,\"method\":\"document/change\",\"params\":{\"uri\":\"$uri\",\"version\":2,\"text\":\"fun changed: int = 9\\n\"}}" \
        '{"schema":1,"id":10,"method":"analyze","params":{"roots":["/tmp/abla-analysis-reopen.ab"]}}' \
        '{"schema":1,"id":7,"method":"shutdown","params":{}}' |
        "$compiler" analyze --stdio
)

# The replies go to a file, not to a pipe: node aborted now and then (*** buffer overflow detected ***, exit 134) reading them from a pipe
# while the suite ran its tests side by side.
replies=$(mktemp)
trap 'rm -f "$replies"' EXIT
printf '%s\n' "$responses" > "$replies"
node -e '
const lines = require("node:fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
if (lines.length !== 10) throw new Error(`expected 10 responses, got ${lines.length}`);
if (lines[2].error?.code !== "stale_document") throw new Error("an older version of an open document was accepted");
if (lines[4].error) throw new Error(`a closed document opened again was refused: ${lines[4].error.code}`);
const document = lines[5].result.documents.find((d) => d.uri === "file:///tmp/abla-analysis-reopen.ab");
if (document?.version !== 1 || document.text !== "fun main: int = 2\n") {
  throw new Error("the document opened again is not the analysed one");
}
// A change to a closed document is refused, and the document stays closed (the analysis does not see its text).
if (lines[7].error?.code !== "document_closed") throw new Error("a change to a closed document was accepted");
if (JSON.stringify(lines[8]).includes("fun changed")) throw new Error("a change to a closed document reopened it");
' "$replies"
echo "analysis reopen: ok"

