// Over TLS, with HTTP/1.1 and HTTP/2: a body that comes at a few bytes a second is cut off, a faster one is answered though it takes longer than the allowance.
// The server's clocks for bodies run a hundred times as fast. Arguments: body-rate.ab's program, certificate, key.
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import {connect as connectH2} from 'node:http2'
import {request} from 'node:https'

const [binary, cert, key] = process.argv.slice(2)
const ca = readFileSync(cert)
const server = spawn(binary, [cert, key], {stdio: ['ignore', 'pipe', 'inherit']})

// Writes `size` bytes every 20 ms until `total` are out or the stream ends; resolves to the answer, or to what ended it.
function upload(stream, size, total) {
    return new Promise(resolve => {
        let left = total
        const timer = setInterval(() => {
            if (left > 0) stream.write(Buffer.alloc(Math.min(size, left), 98))
            left -= size
            if (left <= 0) { clearInterval(timer); stream.end() }
        }, 20)
        const done = result => { clearInterval(timer); resolve(result) }
        const read = from => { let text = ''; from.on('data', chunk => { text += chunk }); from.on('end', () => done(text)) }
        stream.on('error', error => done(error.code))
        if (stream.setNoDelay && !stream.session) stream.on('response', read)
        else read(stream)
    })
}

try {
    const port = Number(String((await once(server.stdout, 'data'))[0]).split(' ')[1])
    const https = () => request({host: '127.0.0.1', port, method: 'POST', path: '/', ca, servername: 'localhost', agent: false})
    const session = connectH2(`https://localhost:${port}`, {ca})
    const http2 = () => session.request({':method': 'POST', ':path': '/'})
    const [slow1, fast1, slow2, fast2] = await Promise.all([upload(https(), 1, 1000), upload(https(), 3000, 90000), upload(http2(), 1, 1000), upload(http2(), 3000, 90000)])
    assert.match(slow1, /^(ECONNRESET|EPIPE)$/, 'HTTP/1.1, slow')
    assert.equal(fast1, 'got 90000', 'HTTP/1.1, fast')
    assert.equal(slow2, 'ERR_HTTP2_STREAM_ERROR', 'HTTP/2, slow')
    assert.equal(fast2, 'got 90000', 'HTTP/2, fast')
    session.destroy()
} finally {
    server.kill('SIGKILL')
}
