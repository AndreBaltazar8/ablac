import assert from "node:assert/strict";
import {spawn} from "node:child_process";
import {once} from "node:events";
import {get} from "node:http";
import {createInterface} from "node:readline";

const child = spawn(process.argv[2], [], {timeout: 15000, killSignal: "SIGKILL"});
const closed = once(child, "close");
let log = "";
child.stderr.setEncoding("utf8").on("data", chunk => log += chunk);
try {
    const lines = createInterface({input: child.stdout});
    const port = Number((await lines[Symbol.asyncIterator]().next()).value);
    assert.ok(port > 0);
    for (const [path, status] of [["/ping?omit=1", 200], ["/missing", 404]]) {
        const request = get({host: "127.0.0.1", port, path, agent: false});
        const [response] = await once(request, "response");
        assert.equal(response.statusCode, status);
        response.resume();
        await once(response, "end");
    }
    child.kill("SIGTERM");
    assert.deepEqual(await closed, [0, null]);
    assert.deepEqual(log.trim().split("\n").map(line => JSON.parse(line)), [
        {method: "GET", path: "/ping", status: 200},
        {method: "GET", path: "/missing", status: 404}
    ]);
} finally {
    if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
}
