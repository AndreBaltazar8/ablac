// One real installer client per case. Count TCP connections too, including
// failed handshakes, and read the private file after the client closes it.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import { once } from 'node:events';
import tls from 'node:tls';

const [binary, cert, key, output, otherCa] = process.argv.slice(2);
const options = { cert: fs.readFileSync(cert), key: fs.readFileSync(key) };
const ok = ['HTTP/1.1 200 OK\r\nTransfer-', 'Encoding: chunked\r\n\r\n', '2\r\nhe\r\n', '3\r\nllo\r\n0\r\n\r\n'];
const cut = ['HTTP/1.1 200 OK\r\nContent-Length: 15\r\n\r\nold suffix'];
const interrupted = '0 download failed: interrupted after 10 bytes (3 tries)';

async function check(name, attempts, expected, body, response) {
    let count = 0;
    const server = tls.createServer(options, socket => {
        let request = '';
        let answered = false;
        socket.on('error', error => { if (name !== 'deadline') throw error; });
        socket.on('data', part => {
            request += part.toString('latin1');
            if (answered || !request.includes('\r\n\r\n')) return;
            answered = true;
            assert.ok(request.startsWith('GET /fixture HTTP/1.1\r\n'));
            const parts = response(count);
            if (!parts) return;
            parts.slice(0, -1).forEach(p => socket.write(p));
            socket.end(parts.at(-1));
        });
    });
    server.on('connection', socket => {
        count++;
        if (name === 'always' || name === 'redirectBudget' || (name === 'once' && count === 1)) socket.destroy();
    });
    server.listen(0, '::1');
    await once(server, 'listening');
    const port = server.address().port;
    if (name === 'refused') await new Promise(resolve => server.close(resolve));
    try {
        const child = spawn(binary, [output, name === 'certificate' ? otherCa : cert,
            String(port), name], { timeout: 15000 });
        let result = '';
        child.stderr.on('data', chunk => { result += chunk; });
        const [code] = await once(child, 'close');
        assert.equal(code, 0, name + ': ' + result);
        assert.equal(count, attempts, name + ': ' + result);
        assert.equal(result.trim(), expected, name);
        assert.equal(fs.readFileSync(output + '/' + name, 'latin1'), body, name);
    } finally { if (server.listening) server.close(); }
}

await check('response', 1, '200', 'hello', () => ok);
await check('refused', 0, '0 download failed: connection failed (3 tries)', '', () => ok);
await check('once', 2, '200', 'hello', () => ok);
await check('always', 3, '0 download failed: TLS handshake failed (3 tries)', '', () => ok);
await check('redirectBudget', 2, '0 download failed: TLS handshake failed (3 tries)', '', () => ok);
await check('certificate', 1, '0 download failed: TLS certificate refused (1 try)', '', () => ok);
await check('restart', 2, '200', 'hello', n => n === 1 ? cut : ok);
await check('cut', 3, interrupted, 'old suffix', () => cut);
await check('chunk', 2, '200', 'hello', n => n === 1 ? ['HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n8\r\npartial'] : ok);
await check('missing', 1, '404', '', () => ['HTTP/1.1 404 Not Found\r\nContent-Length: 3\r\n\r\n']);
await check('badHeaders', 1, '403', '', () => ['HTTP/1.1 403 Forbidden\r\nContent-Len']);
await check('limit', 1, '0 limit', '', () => ['HTTP/1.1 200 OK\r\nContent-Length: 1025\r\n\r\n']);
await check('invalid', 1, '0 invalid', '', () => ['HTTP/1.1 200 OK\r\nContent-Length: x\r\n\r\n']);
// The second read has less than one full timeout left. Giving it a fresh
// budget allows a third connection or misses the deadline diagnostic.
await check('deadline', 2, '0 download failed: interrupted after 0 bytes (2 tries) (deadline reached)',
    '', n => n === 1 ? cut : null);
