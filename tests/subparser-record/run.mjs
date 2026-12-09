// run.mjs COMPILER DIR: hover `.sides` in DIR/main.ab through the analysis service; prints one line "type fromLastBuild" for the
// `$shape` call and one for `sides` in `value.sides`.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import readline from 'node:readline';
import { pathToFileURL } from 'node:url';
const [compiler, dir] = process.argv.slice(2);
const file = `${dir}/main.ab`;
const p = spawn(compiler, ['analyze', '--stdio'], { stdio: ['pipe', 'pipe', 'inherit'], env: process.env });
const lines = readline.createInterface({ input: p.stdout })[Symbol.asyncIterator]();
let id = 0;
async function rpc(method, params) { id++; p.stdin.write(JSON.stringify({ schema: 1, id, method, params }) + '\n'); const n = await lines.next(); return JSON.parse(n.value); }
await rpc('initialize', { workspaceRoots: [dir], clientName: 'record-test', clientVersion: '1', analysisMode: 'graph-v1', unusedImports: false });
const uri = pathToFileURL(file).href;
const buf = fs.readFileSync(file);
await rpc('analyze', { roots: [file] });
async function hover(needle, skip) {
  const at = buf.indexOf(needle) + skip;
  const r = await rpc('query/hover', { uri, offset: at });
  const v = r.result?.value;
  return v ? `${v.type === '' || v.type === 'opaque' ? '-' : v.type} ${v.fromLastBuild}` : 'none';
}
console.log('call', await hover('$shape', 1));
console.log('bound', await hover('value =', 1));
console.log('field', await hover('value.sides', 7));
p.stdin.end(); p.kill();
