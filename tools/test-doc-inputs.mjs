// Run each example in its own copy of the page's files.
import assert from "node:assert/strict";
import {execFile, execFileSync} from "node:child_process";
import {readFileSync, unlinkSync, writeFileSync} from "node:fs";
import {dirname, resolve} from "node:path";
import {once} from "node:events";
import {createServer} from "node:tls";

const [mode, path] = process.argv.slice(2);
const binary = resolve(path);
const cwd = dirname(binary);

function check(args, status, out, err, env = {}) {
    return new Promise((done, reject) => {
        execFile(binary, args, {cwd, timeout: 10000, env: {...process.env, ...env}}, (error, stdout, stderr) => {
            try {
                assert.equal(error ? error.code : 0, status, stdout + stderr);
                assert.match(stdout, out);
                assert.match(stderr, err);
                done();
            } catch (e) { reject(e); }
        });
    });
}

if (mode === "json-state") {
    const file = resolve(cwd, "state.json");
    await check([], 1, /^$/, /^state\.json: .+\n$/);
    async function readOnly(input, status, out, err) {
        writeFileSync(file, input);
        await check([], status, out, err);
        assert.equal(readFileSync(file, "utf8"), input, "the state file must remain intact");
    }
    await readOnly('["' + "a".repeat(1048576) + '"]', 0, /^Items: 1\n$/, /^$/);
    await readOnly('[' + ' '.repeat(16777216) + ']', 1, /^$/, /^state\.json: JSON input is 16777218 bytes\. The limit is 16777216\. .*maximumBytes\.\n$/);
    await readOnly('[', 1, /^$/, /^state\.json: .+\n$/);
    await readOnly('[{"x":0,"x":1}]', 1, /^$/, /^state\.json: .+\n$/);
    await readOnly('{}', 1, /^$/, /^state\.json: expected a list\n$/);
    await readOnly('[]', 0, /^Items: 0\n$/, /^$/);
} else if (mode === "count") {
    await check(["-q", "report.txt"], 0, /^report\.txt\n$/, /^$/);
    await check(["--", "-Ada"], 0, /^counting -Ada\n$/, /^$/);
    await check(["--help"], 0, /^usage: count .*\n[\s\S]*--quiet/, /^$/);
    await check(["--unknown"], 2, /^$/, /^count: unknown option --unknown.*\nusage: count /);
    await check([], 2, /^$/, /^count: .+\nusage: count /);
} else if (mode === "sales") {
    const file = resolve(cwd, "sales.csv");
    await check([], 0, /^units: 5\n$/, /^$/);
    for (const [data, error] of [
        ["units\n?", /^sales\.csv: Record 2, units: expected a signed 64-bit integer\n$/],
        ['name,units\n"green\ntea",1\nOil,?', /^sales\.csv: Record 3, units: expected a signed 64-bit integer\n$/],
        ["units\n9223372036854775807\n1", /^sales\.csv: Record 3, units: total is out of range\n$/],
        ["sku\n1", /^sales\.csv: .+\n$/],
        ['units\n"unclosed', /^sales\.csv: .+\n$/],
    ]) {
        writeFileSync(file, data);
        await check([], 1, /^$/, error);
    }
    unlinkSync(file);
    await check([], 1, /^$/, /^sales\.csv: .+\n$/);
} else {
    assert.equal(mode, "https-total");
    execFileSync("openssl", ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
        "-nodes", "-keyout", "key.pem", "-out", "ca.pem", "-days", "2", "-subj", "/CN=127.0.0.1",
        "-addext", "subjectAltName=IP:127.0.0.1"], {cwd});
    const ca = resolve(cwd, "ca.pem");
    let reply;
    const server = createServer({cert: readFileSync(ca), key: readFileSync(resolve(cwd, "key.pem"))}, socket => {
        let request = "";
        socket.on("data", chunk => {
            request += chunk;
            if (request.includes("\r\n\r\n")) {
                assert(request.startsWith("GET /total HTTP/1.1\r\n"));
                socket.end(reply);
            }
        });
    });
    server.listen(0, "127.0.0.1");
    await once(server, "listening");
    const env = {PORT: String(server.address().port), NIX_SSL_CERT_FILE: ca};
    const fail = err => check([], 1, /^$/, err, env);
    const respond = (body, status = 200, length = body.length) => {
        reply = `HTTP/1.1 ${status} Response\r\nContent-Type: application/json\r\nContent-Length: ${length}\r\nConnection: close\r\n\r\n${body}`;
    };
    try {
        respond('{"total":42}');
        await check([], 0, /^total: 42\n$/, /^$/, env);
        await check([], 1, /^$/, /^GET \/total: invalid PORT\n$/, {...env, PORT: "0"});
        await check([], 1, /^$/, /^GET \/total: tls\n$/, {...env, NIX_SSL_CERT_FILE: ""});
        respond("{}", 503);
        await fail(/^GET \/total: HTTP 503\n$/);
        respond("{}", 200, 3);
        await fail(/^GET \/total: incomplete response\n$/);
        respond("{");
        await fail(/^GET \/total: unterminated JSON object\n$/);
        for (const body of ["{}", '{"total":"42"}']) {
            respond(body);
            await fail(/^GET \/total: expected integer total\n$/);
        }
    } finally {
        server.close();
    }
    await fail(/^GET \/total: refused\n$/);
}
