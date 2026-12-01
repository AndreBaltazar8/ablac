// The reference verdicts of a real node:http server (http.createServer, its default options, on 127.0.0.1) for the streams of
// gen.mjs or gen-smuggle.mjs, in oracle-llhttp.mjs's format: one line per stream,
//   <id>\t<R:method path bodyhex> | ... | E:<code> (the server refused: its clientError) or I (nothing was served)
// Each stream is written on a connection of its own, which is then half-closed; the server answers every request it serves, and
// the stream is done when the server closes the connection (or after a few seconds). Unlike oracle-llhttp.mjs this has the
// server's own rules on top of llhttp: its header size limit (16 KiB), Host, Expect, Upgrade and CONNECT handling.
//   node oracle-server.mjs cases.tsv > server.tsv
import { readFileSync } from "node:fs";
import http from "node:http";
import net from "node:net";

const lines = readFileSync(process.argv[2], "latin1").split("\n").filter(Boolean);
const originForm = (target) => { const m = /^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\/]*(.*)$/.exec(target); return m ? (m[1] || "/") : target; };
const byPort = new Map();
const server = http.createServer((req, res) => {
    const record = byPort.get(req.socket.remotePort);
    const body = [];
    req.on("data", (b) => body.push(Buffer.from(b)));
    req.on("end", () => {
        record?.verdict.push(`R:${req.method} ${originForm(String(req.url).split("?")[0])} ${Buffer.concat(body).toString("hex") || "-"}`);
        res.end("ok");
    });
});
server.on("clientError", (error, socket) => {
    byPort.get(socket.remotePort)?.verdict.push(`E:${error.code ?? error.message}`);
    socket.destroy();
});
server.on("upgrade", (req, socket) => { byPort.get(socket.remotePort)?.verdict.push(`U:${req.method} ${req.url}`); socket.destroy(); });
server.on("connect", (req, socket) => { byPort.get(socket.remotePort)?.verdict.push(`C:${req.url}`); socket.destroy(); });
server.on("connection", (socket) => {
    socket.on("close", () => { const record = byPort.get(socket.remotePort); if (record) record.closed(); });
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const { port } = server.address();

function run(id, stream) {
    return new Promise((resolve) => {
        const client = net.connect(port, "127.0.0.1");
        let record;
        let done = false;
        const finish = () => { if (done) return; done = true; clearTimeout(timer); client.destroy(); byPort.delete(record.port); resolve(`${id}\t${record.verdict.length === 0 ? "I" : record.verdict.join(" | ")}`); };
        const timer = setTimeout(() => finish(), 5000);
        client.on("connect", () => {
            record = { port: client.localPort, verdict: [], closed: () => setImmediate(finish) };
            byPort.set(record.port, record);
            client.end(stream);
        });
        client.on("data", () => {});
        client.on("error", () => {});
        client.on("close", () => { if (record) setTimeout(finish, 50); });
    });
}

const results = new Array(lines.length);
let next = 0;
async function worker() {
    while (next < lines.length) {
        const i = next++;
        const [id, , hex] = lines[i].split("\t");
        results[i] = await run(id, Buffer.from(hex, "hex"));
    }
}
await Promise.all(Array.from({ length: 16 }, worker));
server.close();
console.log(results.join("\n"));
