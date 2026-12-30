// A file spanning several TLS records, followed by another request in the
// last record. Verify every response byte, including non-UTF-8 body bytes.
import {spawn} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {createInterface} from 'node:readline'
import {connect} from 'node:tls'
import {once} from 'node:events'
import assert from 'node:assert/strict'

const [binary, cert, key] = process.argv.slice(2)
const server = spawn(binary, [cert, key], {stdio: ['ignore', 'pipe', 'inherit'], timeout: 20000})
let client
try {
    const lines = createInterface({input: server.stdout})
    const [line] = await once(lines, 'line')
    assert.match(line, /^listening \d+$/)
    client = connect({host: '127.0.0.1', port: Number(line.split(' ')[1]),
        servername: 'localhost', ca: readFileSync(cert), ALPNProtocols: ['http/1.1']})
    await once(client, 'secureConnect')
    const body = Buffer.alloc(102400)
    for (let i = 0; i < body.length; i++) body[i] = (i * 13 + (i >> 10)) & 255
    const head = n => Buffer.from('POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: ' + n + '\r\n\r\n')
    client.write(Buffer.concat([head(body.length), body, head(3), Buffer.from('end')]))
    let data = Buffer.alloc(0)
    const expected = [Buffer.concat([Buffer.from('['), body, Buffer.from(']')]), Buffer.from('[end]')]
    for await (const chunk of client) {
        data = Buffer.concat([data, chunk])
        while (expected.length) {
            const end = data.indexOf('\r\n\r\n')
            if (end < 0 || data.length < end + 4 + expected[0].length) break
            assert.match(data.subarray(0, end).toString(), /^HTTP\/1\.1 200 /)
            const answer = expected.shift()
            assert.deepEqual(data.subarray(end + 4, end + 4 + answer.length), answer)
            data = data.subarray(end + 4 + answer.length)
        }
        if (!expected.length) break
    }
    assert.equal(expected.length, 0)
} finally {
    client?.destroy()
    server.kill()
}
