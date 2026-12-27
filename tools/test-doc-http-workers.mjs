// Exercise both listeners without assuming how Linux distributes connections.
import assert from "node:assert/strict";
import {spawn} from "node:child_process";
import {once} from "node:events";
import {get} from "node:http";
import {createInterface} from "node:readline";

const workers = [];
async function start(port) {
    const child = spawn(process.argv[2], [String(port)], {
        timeout: 15000, killSignal: "SIGKILL", stdio: ["ignore", "pipe", "inherit"]
    });
    const closed = once(child, "close");
    const worker = {child, closed};
    workers.push(worker);
    const lines = createInterface({input: child.stdout});
    worker.port = Number((await lines[Symbol.asyncIterator]().next()).value);
    assert(worker.port > 0, "worker did not report a listening port");
    return worker;
}

async function ping(port) {
    const request = get({host: "127.0.0.1", port, path: "/ping", agent: false});
    const [response] = await once(request, "response");
    assert.equal(response.statusCode, 200);
    let body = "";
    for await (const chunk of response) body += chunk;
    assert.equal(body, '{"ok":true,"id":42}');
}

async function stop({child, closed}) {
    assert(child.kill("SIGTERM"));
    assert.deepEqual(await closed, [0, null]);
}

try {
    const first = await start(0);
    await ping(first.port);
    const second = await start(first.port);
    assert.equal(second.port, first.port);
    await stop(first);
    await ping(first.port);
    await stop(second);
} finally {
    for (const {child} of workers) {
        if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
    }
}
