// Each server reports when its only connection closes, even if the client never reads.
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import {createServer, createConnection} from 'node:net'
import {connect} from 'node:tls'

const [binary, cert, key] = process.argv.slice(2)
async function ask(path, version, {stalled = false, holdFin = false} = {}) {
    const server = spawn(binary, [cert, key], {stdio: ['ignore', 'pipe', 'inherit']})
    const exited = once(server, 'close')
    let client, proxy, upstream
    try {
        const [start] = await Promise.race([once(server.stdout, 'data'), exited])
        let port = Number(String(start).split(' ')[1])
        assert.ok(port > 0)
        // Relay the encrypted close_notify but keep TCP open. The TLS
        // session itself must surface EOF after the last write drains.
        if (holdFin) {
            const target = port
            proxy = createServer({allowHalfOpen: true}, socket => {
                upstream = createConnection(target, '127.0.0.1')
                socket.pipe(upstream, {end: false})
                upstream.pipe(socket)
            })
            proxy.listen(0, '127.0.0.1')
            await once(proxy, 'listening')
            port = proxy.address().port
        }
        let report = ''
        server.stdout.on('data', chunk => { report += chunk })
        client = connect({
            host: '127.0.0.1', port, servername: 'localhost', ca: readFileSync(cert),
            ALPNProtocols: ['http/1.1'], allowHalfOpen: true, minVersion: version, maxVersion: version
        })
        const chunks = []
        client.on('data', chunk => chunks.push(chunk))
        client.pause()
        const finished = once(client, 'close')
        await once(client, 'secureConnect')
        client.end(`GET ${path} HTTP/1.1\r\nHost: localhost\r\n\r\n`)
        if (!stalled) setTimeout(() => client.resume(), path === '/big' ? 100 : 0)
        const [code] = await exited
        assert.equal(code, 0)
        if (stalled) client.destroy()
        await finished
        const [, elapsed, passes, aborts] = report.trim().split(' ').map(Number)
        if (holdFin) assert.ok(elapsed < 4000, report)
        assert.equal(aborts, path === '/up' ? 1 : 0, report)
        const response = Buffer.concat(chunks).toString()
        if (stalled) {
            assert.ok(elapsed >= 1950 && elapsed < 4000 && passes < 500, report)
        } else if (path === '/up') {
            assert.ok(elapsed < 1500 && !response, report)
        } else if (version === 'TLSv1.2') {
            // Immediate reciprocal shutdown leaves no time for a blocked reply.
            assert.ok(response.length < 3000000, report)
        } else {
            const end = response.indexOf('\r\n\r\n')
            assert.ok(end > 0 && response.startsWith('HTTP/1.1 200'))
            assert.ok(response.slice(end + 4) === (path === '/' ? 'hello' : 'x'.repeat(3000000)), `${response.length} bytes, ${report}`)
        }
    } finally {
        client?.destroy()
        upstream?.destroy()
        proxy?.close()
        server.kill()
    }
}
await ask('/', 'TLSv1.3')
await ask('/big', 'TLSv1.3')
await ask('/up', 'TLSv1.3')
await ask('/big', 'TLSv1.3', {stalled: true})
await ask('/big', 'TLSv1.3', {holdFin: true})
await ask('/big', 'TLSv1.2')
console.log('http-event half-close TLS ok')
