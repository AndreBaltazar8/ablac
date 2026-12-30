// Feed both requests in one TLS record. The server checks its two
// queued-response timestamps before closing with the second still pending.
import {spawn} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {createInterface} from 'node:readline'
import {connect} from 'node:tls'

const [binary, cert, key] = process.argv.slice(2)
const server = spawn(binary, [cert, key], {stdio: ['ignore', 'pipe', 'inherit'], timeout: 20000})
let client
createInterface({input: server.stdout}).on('line', line => {
    if (line === 'queued') {
        // Keep the first response blocked until the clock has started.
        // Read one body worth of bytes (the head counts too), then pause.
        // A client left flowing can drain the entire second response in one pass.
        setTimeout(() => {
            let received = 0
            client.on('data', chunk => {
                received += chunk.length
                if (received >= 1500000) client.pause()
            })
            client.resume()
        }, 20)
        return
    }
    if (!line.startsWith('listening ')) throw Error(line)
    client = connect({
        host: '127.0.0.1', port: Number(line.split(' ')[1]), servername: 'localhost',
        ca: readFileSync(cert), ALPNProtocols: ['http/1.1']
    }, () => {
        client.write('GET /big HTTP/1.1\r\nHost: localhost\r\n\r\n'.repeat(2))
        client.pause()
    })
    client.on('error', error => {
        if (error.code !== 'ECONNRESET') console.error(error)
    })
})
server.on('close', (code, signal) => {
    client?.destroy()
    if (code !== 0 || !client) throw Error('TLS pipeline failed with ' + (signal ?? code))
})
