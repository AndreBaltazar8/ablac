// Drive the exact program extracted by test-doc-examples.sh.
import assert from "node:assert/strict";
import {spawn} from "node:child_process";
import {once} from "node:events";
import {createConnection} from "node:net";
import {createInterface} from "node:readline";
import {setTimeout as delay} from "node:timers/promises";

function start(port) {
    const child = spawn(process.argv[2], [String(port)], {timeout: 10000});
    const status = once(child, "close").then(([code, signal]) => {
        assert.equal(signal, null, "server did not stop");
        return code;
    });
    let errors = "";
    child.stderr.on("data", chunk => { errors += chunk; });
    return {child, status, errors: () => errors};
}

async function session(kind) {
    const server = start(0);
    const sockets = [];
    let timer;
    try {
        const lines = createInterface({input: server.child.stdout});
        const port = Number((await lines[Symbol.asyncIterator]().next()).value);
        assert(port > 0, server.errors());
        if (kind === "exchange") {
            const busy = start(port);
            assert.equal(await busy.status, 1);
            assert.match(busy.errors(), /listen failed/);
        }
        for (let i = 0; i < 2; i++) {
            const socket = createConnection({host: "127.0.0.1", port});
            sockets.push(socket);
            await once(socket, "connect");
        }
        const [a, b] = sockets;
        if (kind === "exchange") {
            const replies = createInterface({input: a})[Symbol.asyncIterator]();
            const messages = createInterface({input: b})[Symbol.asyncIterator]();
            a.write("hel");
            await delay(50);
            a.write("lo\nsecond\n");
            assert.equal((await messages.next()).value, "hello");
            b.write("ok\n");
            assert.equal((await replies.next()).value, "ok");
            assert.equal((await messages.next()).value, "second");
            b.end();
        } else {
            // Complete one turn so the idle/slow clock starts on a known reply.
            const received = once(b, "data");
            a.write("ready\n");
            await received;
            if (kind === "slow") timer = setInterval(() => b.write("x"), 150);
            const startTime = performance.now();
            await once(a, "end");
            const elapsed = performance.now() - startTime;
            assert(elapsed >= 500 && elapsed < 4000, kind + " elapsed ms " + elapsed);
        }
        assert.equal(await server.status, 0, server.errors());
    } finally {
        clearInterval(timer);
        for (const socket of sockets) socket.destroy();
        server.child.kill();
    }
}

for (const kind of ["exchange", "idle", "slow"]) await session(kind);
