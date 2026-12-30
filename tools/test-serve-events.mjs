// The compiler may have a launcher and a supervisor. Inspect only this
// test's process tree. Polling remains supported on hosts without watches.
import {spawn} from 'node:child_process'
import {setTimeout as delay} from 'node:timers/promises'
import fs from 'node:fs'
import assert from 'node:assert/strict'

const source = value => 'import "abla/io"\nfun main { println("' + value + '") }\n'
const main = 'main.ab'
fs.mkdirSync('build', {recursive:true})
fs.writeFileSync(main, source('before'))
const child = spawn(process.argv[2], ['serve', main], {detached:true, env:{...process.env,ABLA_COMPILER_MEMORY_TRACE:'1'}, stdio:['ignore','pipe','pipe']})
let log = '', out = ''
child.stdout.on('data', data => out += data)
child.stderr.on('data', data => log += data)
const replies = () => (log.match(/reloaded generation/g) || []).length
const rejected = () => (log.match(/reload rejected/g) || []).length
async function until(predicate, what) {
    for (let i=0; i<1200; i++) {
        if (predicate()) return
        if (child.exitCode != null) break
        await delay(50)
    }
    throw Error(what + '\n' + log.slice(-3000) + '\n' + out.slice(-300))
}
async function result(value) {
    await until(() => out.split('\n').includes(value), value)
}
function watches(pid) {
    const proc = '/proc/' + pid
    let result = []
    try {
        for (const fd of fs.readdirSync(proc+'/fdinfo')) {
            const info = fs.readFileSync(proc+'/fdinfo/'+fd,'utf8')
            if (info.includes('inotify wd:')) result.push(info)
        }
        for (const next of fs.readFileSync(proc+'/task/'+pid+'/children','utf8').trim().split(' ')) {
            if (next) result.push(...watches(next))
        }
    } catch (e) {
        if (e.code !== 'ENOENT' && e.code !== 'EACCES') throw e
    }
    return result
}
function replace(file,text) {
    fs.writeFileSync('tmp-save',text)
    fs.renameSync('tmp-save',file)
}
try {
    await result('before')
    await delay(100)
    for (const info of watches(child.pid)) {
        const flags = parseInt(info.match(/flags:\s+([0-7]+)/)[1],8)
        assert(flags & 0o2000000,'queue must close on exec')
        const masks = Array.from(info.matchAll(/ mask:([a-f0-9]+)/g),m => parseInt(m[1],16))
        assert(masks.some(mask => (mask & 192) === 192),'missing move events')
    }
    replace(main,source('renamed'))
    await result('renamed')
    for (const ms of [5,20,50]) {
        const file = fs.openSync(main,'w')
        const text = source('pause'+ms)
        const split = ms===5 ? 0 : text.length-6
        fs.writeSync(file,text.slice(0,split))
        await delay(ms)
        fs.writeSync(file,text.slice(split))
        fs.closeSync(file)
        await result('pause'+ms)
    }
    // Two closes, so even a CLOSE_WRITE watcher can see the partial save.
    for (const ms of [5,20,50]) {
        const text = source("append"+ms)
        const split = ms===5 ? 0 : text.length-6
        fs.writeFileSync(main,text.slice(0,split))
        await delay(ms)
        fs.appendFileSync(main,text.slice(split))
        await result("append"+ms)
    }
    assert(!log.includes("error["),log)
    assert.equal(rejected(),0,log)
    const n = replies()
    for (let i=0; i<200; i++) replace(main,source('burst'+i))
    await result('burst199')
    await delay(300)
    assert(replies()-n<=2,log)
    fs.writeFileSync('dep.ab','fun answer: string = "added"\n')
    replace(main,'import "abla/io"\nimport "dep.ab"\nfun main { println(answer()) }\n')
    await result('added')
    fs.unlinkSync('dep.ab')
    await until(() => rejected()===1,'deleted import')
    replace('dep.ab','fun answer: string = "restored"\n')
    await result('restored')
    // A rename of the target in another directory is invisible to the
    // symlink's parent and does not write to the old inode.
    fs.mkdirSync('target')
    fs.writeFileSync('target/file','fun answer: string = "linked"\n')
    fs.symlinkSync('target/file','link')
    fs.renameSync('link','dep.ab')
    await result('linked')
    fs.writeFileSync('target/save','fun answer: string = "silent"\n')
    fs.renameSync('target/save','target/file')
    await result('silent')
    replace(main,source('removed'))
    await result('removed')
    const last = replies()
    fs.writeFileSync('dep.ab','broken')
    fs.appendFileSync('server.log','noise')
    await delay(1250)
    assert.equal(replies(),last,log)
    assert.equal(rejected(),1,log)
    // A formatter may replace the whole read set in one pass.
    let imports = ''
    for (let i=0; i<200; i++) {
        fs.writeFileSync('m'+i+'.ab','fun v'+i+': int = 0\n')
        imports += 'import "m'+i+'.ab"\n'
    }
    replace(main,imports+'import "abla/io"\nfun main { println("group-${v0()}-${v199()}") }\n')
    await result('group-0-0')
    const before = replies()
    for (let i=0; i<200; i++) replace('m'+i+'.ab','fun v'+i+': int = 1\n')
    await result('group-1-1')
    await delay(300)
    assert(replies()-before<=2,log)
    assert.equal(rejected(),1,log)
    // A non-regular import target has a real revision. Rechecking an
    // unchanged error must neither swallow it nor trigger another build.
    fs.unlinkSync('dep.ab')
    fs.mkdirSync('dep.ab')
    const attempts = () => (log.match(/graph\.acquire:main\.ab /g) || []).length
    const initial = attempts()
    replace(main,'import "abla/io"\nimport "dep.ab"\nfun main { println(answer()) }\n')
    await until(() => rejected()===2 || attempts()>initial+1,'directory import')
    await delay(1200)
    assert.equal(attempts()-initial,1,log.slice(-1500))
    assert.equal(rejected(),2)
    assert(log.includes('`dep.ab` is a folder'),log.slice(-1500))
    fs.rmdirSync('dep.ab')
    replace('dep.ab','fun answer: string = "regular"\n')
    await result('regular')
    console.log('serve events passed')
} finally {
    try { process.kill(-child.pid,'SIGTERM') } catch {}
}
