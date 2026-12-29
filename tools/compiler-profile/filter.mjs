// Merge by LLVM's exact profile name, hash and counter count. Compare to the
// original training map every time so successive releases cannot reset drift.
import { readFileSync } from 'node:fs';

const budget = 8;
const namePattern = /^[A-Za-z0-9_;]+$/;
const numberPattern = /^(0|[1-9][0-9]{0,19})$/;
function requireRecord(ok, message) {
    if (!ok) throw new Error(message);
}
function integer(value) {
    requireRecord(typeof value === 'string' && numberPattern.test(value) &&
        BigInt(value) <= 0xffffffffffffffffn, 'invalid profile integer');
    return value; // hashes and large counts must never pass through a JS number
}
function readMap(file) {
    const map = new Map();
    const lines = readFileSync(file, 'utf8').split('\n');
    requireRecord(lines.pop() === '' && lines.length, 'empty or truncated map');
    for (const line of lines) {
        const [name, hash, count, ...extra] = line.split('\t');
        requireRecord(!extra.length && namePattern.test(name), 'bad map entry');
        requireRecord(!map.has(name), 'duplicate name ' + name);
        requireRecord(integer(count) !== '0', 'empty counters');
        map.set(name, integer(hash) + '/' + count);
    }
    return map;
}

function filter(training, candidate, file) {
    const dropped = new Set();
    let added = 0;
    for (const [name, key] of training) {
        if (candidate.get(name) === key) continue;
        console.error('PGO drop', name, key, '->', candidate.get(name) ?? 'removed');
        dropped.add(name);
    }
    for (const [name, key] of candidate) {
        if (!training.has(name)) {
            console.error('PGO new', name, key);
            ++added;
        }
    }
    console.error('PGO drift', dropped.size, 'dropped,', added, 'new');
    requireRecord(dropped.size <= budget && added <= budget, 'profile drift exceeds budget, retrain');

    // Only canonical llvm-profdata merge --text edge counts. The linker can
    // remove instrumented functions, so the profile is a subset of the map.
    const header = '# IR level Instrumentation Flag\n:ir\n';
    const text = readFileSync(file, 'utf8');
    requireRecord(text.startsWith(header), 'invalid IR profile header');
    const records = text.slice(header.length).split('\n\n');
    requireRecord(records.pop() === '', 'truncated profile');
    const seen = new Set();
    const kept = [];
    for (const record of records) {
        const [name, hashLabel, hash, sizeLabel, size, countsLabel, ...counts] = record.split('\n');
        requireRecord(!seen.has(name), 'duplicate name ' + name);
        seen.add(name);
        requireRecord(hashLabel === '# Func Hash:' && sizeLabel === '# Num Counters:' &&
            countsLabel === '# Counter Values:' && String(counts.length) === size,
            'malformed profile for ' + name);
        requireRecord(training.get(name) === integer(hash) + '/' + size, 'unrecognized key ' + name);
        counts.forEach(integer);
        if (!dropped.has(name)) kept.push(record);
    }
    requireRecord(kept.length, 'empty profile');
    console.error('PGO retained', kept.length, 'of', seen.size, 'records');
    return header + kept.join('\n\n') + '\n\n';
}

try {
    const [training, candidate, file] = process.argv.slice(2);
    process.stdout.write(filter(readMap(training), readMap(candidate), file));
} catch (error) {
    console.error('compiler profile:', error.message);
    process.exitCode = 1;
}
