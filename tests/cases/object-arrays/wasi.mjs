// Runs a wasm32-wasi program of tools/test-object-arrays.sh with Node's WASI.
import { readFileSync } from 'node:fs'
import { WASI } from 'node:wasi'
const wasi = new WASI({ version: 'preview1', args: [process.argv[2]], returnOnExit: true })
const module = await WebAssembly.compile(readFileSync(process.argv[2]))
process.exitCode = wasi.start(await WebAssembly.instantiate(module, wasi.getImportObject()))
