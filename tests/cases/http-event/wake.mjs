// Exercise run itself, including the waits with no clients. step callers
// have their own timeout and never take this path.
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {readdirSync, readlinkSync, readFileSync} from 'node:fs'
import {connect} from 'node:net'
import {createInterface} from 'node:readline'
import {setTimeout as delay} from 'node:timers/promises'

const workers = new Set()
function descriptors(p) {
    const dir = '/proc/' + p.pid + '/fd/'
    try {
        return readdirSync(dir).filter(name => Number(name) >= 3).map(name => readlinkSync(dir + name))
    } catch (e) {
        // A descriptor closed during enumeration, or a process that is exiting: it has no memory left, and Linux then
        // refuses the directory instead of calling it missing.
        if (e.code !== 'ENOENT' && e.code !== 'EACCES') throw e
        return []
    }
}
const timers = p => descriptors(p).filter(x => x === 'anon_inode:[timerfd]').length
const sockets = p => descriptors(p).filter(x => x.startsWith('socket:')).length
async function until(test) {
    const end = performance.now() + 5000
    while (!test()) {
        assert(performance.now() < end, 'worker did not reach expected state')
        await delay(5)
    }
}
async function worker({port = 0, idle = 30000, head = 30000, limited = false, binary = process.argv[2]} = {}) {
    // Limit to stdin/out/err, listener, poller, signalfd and one accepted
    // peer. timerfd_create has to fail, leaving the timed wait in force.
    const cmd = [binary, port, idle, head]
    if (limited) cmd.unshift('bash', '-ec', 'ulimit -Sn 7; exec "$@"', '_')
    const p = spawn(cmd[0], cmd.slice(1), {
        stdio: ['ignore', 'pipe', 'inherit'], timeout: 20000, killSignal: 'SIGKILL'
    })
    workers.add(p)
    p.done = once(p, 'exit')
    p.lines = createInterface({input: p.stdout})[Symbol.asyncIterator]()
    const msg = (await p.lines.next()).value
    assert.match(msg, /^port [1-9][0-9]*$/)
    p.port = Number(msg.slice(5))
    await until(() => descriptors(p).includes('anon_inode:[signalfd]'))
    return p
}
async function finish(p) {
    const msg = (await p.lines.next()).value
    assert.match(msg, /^done [0-9]+$/)
    assert.equal(timers(p), 0)
    assert.deepEqual(await p.done, [0, null])
    workers.delete(p)
    return Number(msg.slice(5))
}
async function peer(p) {
    const s = connect(p.port, '127.0.0.1')
    await once(s, 'connect')
    return s
}
function send(s, path = '/') {
    s.write('GET ' + path + ' HTTP/1.1\r\nHost: localhost\r\n\r\n')
}
async function roundtrip(s) {
    send(s)
    let reply = ''
    while (!reply.endsWith('\r\n\r\nok')) reply += (await once(s, 'data'))[0]
    assert.match(reply, /^HTTP\/1.1 200 /)
}
async function expiry(head, limited, busy) {
    const p = await worker({idle: busy ? 0 : 30000, head, limited})
    const slow = await peer(p)
    await roundtrip(slow)
    if (!limited && !busy) await until(() => timers(p) === 1)
    else assert.equal(timers(p), 0)
    const active = busy ? await peer(p) : null
    const end = once(slow, 'end').then(() => performance.now())
    const start = performance.now()
    slow.write('G') // shorten the idle deadline, or add the first clock
    if (active) {
        do { await roundtrip(active) } while (!slow.readableEnded)
    }
    const elapsed = (await end) - start
    assert(elapsed >= head - 5 && elapsed < head + 600, 'head ' + head + ' expired at ' + elapsed)
    p.kill()
    await finish(p)
}
try {
    await expiry(200, false, false)
    await expiry(1120, false, false)
    await expiry(220, true, false)
    await expiry(240, false, true)

    // A second signal during drain must leave the queued bytes intact.
    const p = await worker()
    const client = await peer(p)
    send(client, '/big')
    await once(client, 'readable')
    p.kill()
    await until(() => sockets(p) === 1)
    p.kill()
    const chunks = []
    for await (const chunk of client) chunks.push(chunk)
    const data = Buffer.concat(chunks)
    assert.equal(data.length - data.indexOf('\r\n\r\n') - 4, 6000000)
    assert(data.subarray(data.indexOf('\r\n\r\n') + 4).equals(Buffer.alloc(6000000, 120)))
    await finish(p)

    // The main loop is idle with connected clients. Its worker has a
    // separate poller driven by step and must not consume the signal.
    const main = await worker({binary: process.argv[4]})
    const message = (await main.lines.next()).value
    assert.match(message, /^step [1-9][0-9]*$/)
    const remote = await peer({port: Number(message.slice(5))})
    await roundtrip(remote)
    for (let i = 0; i < 3; ++i) await peer(main)
    await until(() => sockets(main) === 6 && /ep(oll|_poll)/.test(
        readFileSync('/proc/' + main.pid + '/wchan', 'utf8')))
    const stopped = performance.now()
    main.kill()
    assert.deepEqual(await main.done, [0, null])
    workers.delete(main)
    assert(performance.now() - stopped < 500, 'step worker delayed shutdown')

    // A handler can consume SIGTERM itself. run must observe the latch
    // without waiting for another edge.
    const handler = await worker()
    const caller = await peer(handler)
    send(caller, '/consume')
    assert.equal((await handler.lines.next()).value, 'consume')
    handler.kill()
    assert.equal(await finish(handler), 1)

    // Queue more than the maximum 1024 events before SIGTERM. Refill
    // each peer as it gets a reply, so waiting for an empty batch would
    // never stop. Under level-triggered epoll's round-robin selection
    // the signal must reach the server within two batches.
    if (process.argv[3] === 'full') {
        const busy = await worker()
        const clients = []
        for (let i = 0; i < 1100; ++i) {
            const c = await peer(busy)
            c.on('error', e => { if (!['EPIPE', 'ECONNRESET'].includes(e.code)) throw e })
            let response = ''
            c.on('data', data => {
                response += data
                if (response.endsWith('\r\n\r\nok')) {
                    response = ''
                    if (c.writable) send(c)
                }
            })
            clients.push(c)
        }
        await until(() => sockets(busy) === 1101)
        busy.kill('SIGSTOP')
        await until(() => /State:\s+T/.test(readFileSync('/proc/' + busy.pid + '/status', 'utf8')))
        for (const c of clients) send(c)
        busy.kill()
        busy.kill('SIGCONT')
        const served = await finish(busy)
        assert(1024 <= served && served <= 2048, 'two-batch shutdown: ' + served)
        console.log('HTTP SIGTERM after full batch:', served)
    }

    // Each process on the shared port owns its own timer, independent
    // of how many clients were assigned to it.
    const first = await worker()
    const group = [first, await worker(first), await worker(first)]
    for (let i = 0; i < 128 && !group.every(x => timers(x) === 1); ++i)
        await roundtrip(await peer(first))
    assert(group.every(x => timers(x) === 1))
    for (const x of group) x.kill()
    await Promise.all(group.map(finish))
    console.log('HTTP run wakeups ok')
} finally {
    for (const p of workers) p.kill('SIGKILL')
}
