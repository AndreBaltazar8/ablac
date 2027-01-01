// Over TLS: a client that sends the whole of a body over the limit, and reads only then, gets the 413 and an orderly end. Arguments: too-large.ab's program, certificate, key.
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import {connect} from 'node:tls'

const [binary, cert, key] = process.argv.slice(2)
const server = spawn(binary, [cert, key], {stdio: ['ignore', 'pipe', 'inherit']})
try {
    const port = Number(String((await once(server.stdout, 'data'))[0]).split(' ')[1])
    for (const version of ['TLSv1.3', 'TLSv1.2']) for (const size of [100001, 200000, 20000000, 100000]) {
        const client = connect({host: '127.0.0.1', port, servername: 'localhost', ca: readFileSync(cert), allowHalfOpen: true, minVersion: version, maxVersion: version})
        await once(client, 'secureConnect')
        client.pause()
        let answer = ''
        client.on('data', chunk => { answer += chunk })
        client.write(`POST / HTTP/1.1\r\nHost: a\r\nContent-Length: ${size}\r\n\r\n`)
        await new Promise((resolve, reject) => { client.once('error', reject); client.write(Buffer.alloc(size, 98), error => error ? reject(error) : resolve()) })
        client.resume()
        if (size > 100000) await once(client, 'end')
        else while (!answer.includes('got ')) await once(client, 'data')
        client.destroy()
        assert.match(answer, size > 100000 ? /^HTTP\/1\.1 413 [^]*request body too large$/ : /^HTTP\/1\.1 200 [^]*got 100000$/, `${version} ${size}`)
    }
} finally {
    server.kill('SIGKILL')
}
