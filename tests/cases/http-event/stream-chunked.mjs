// Chunk sizes that do not fit, sent to a streaming route over TLS: each is answered with 400, a chunk over the route's limit with 413, the
// connection closes, and the same server answers the next client (stream-chunked.ab with a certificate and a key).
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import {connect} from 'node:tls'

const [binary, cert, key] = process.argv.slice(2)
const server = spawn(binary, [cert, key], {stdio: ['ignore', 'pipe', 'inherit']})
const exited = once(server, 'close')
const [start] = await Promise.race([once(server.stdout, 'data'), exited])
const port = Number(String(start).split(' ')[1])
assert.ok(port > 0, 'the server did not start')

// The status line of the answer once the connection has ended ("" when there was none).
async function ask(request, version) {
    const client = connect({
        host: '127.0.0.1', port, servername: 'localhost', ca: readFileSync(cert), ALPNProtocols: ['http/1.1'], minVersion: version, maxVersion: version
    })
    const chunks = []
    client.on('data', chunk => chunks.push(chunk))
    client.on('error', () => {})
    client.on('secureConnect', () => client.write(request))
    await Promise.race([once(client, 'close'), exited.then(() => { throw new Error(`the server ended at ${JSON.stringify(request.slice(-60))}`) })])
    return Buffer.concat(chunks).toString('latin1').split('\r\n')[0]
}

const post = (path, body) => `POST ${path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n${body}`
const get = path => `GET ${path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n`
try {
    for (const version of ['TLSv1.3', 'TLSv1.2']) {
        for (const size of ['8000000000000000', 'FFFFFFFFFFFFFFFF', '7FFFFFFFFFFFFFFF', '10000000000000005', '8000000000000000;a=b']) {
            assert.equal(await ask(post('/up', `${size}\r\nhello\r\n0\r\n\r\n`), version), 'HTTP/1.1 400 Bad Request', `${version} ${size}`)
            assert.equal(await ask(get('/'), version), 'HTTP/1.1 200 OK', `${version} the client after ${size}`)
        }
        assert.equal(await ask(post('/up', '0000000000000005\r\nhello\r\n0\r\n\r\n'), version), 'HTTP/1.1 200 OK', `${version} leading zeros`)
        assert.equal(await ask(post('/small', '5\r\nhello\r\n4\r\nabcd\r\n0\r\n\r\n'), version), 'HTTP/1.1 413 Payload Too Large', `${version} over the limit`)
    }
    assert.equal(await ask(get('/stop'), 'TLSv1.3'), 'HTTP/1.1 200 OK')
    const [code] = await exited
    assert.equal(code, 0)
} finally {
    server.kill()
}
console.log('http-event stream-chunked tls ok')
