// Check emitted LLVM call and global references from the locked allocator bodies.
import { readFileSync } from 'node:fs';

const rootsByTarget = {
  native: [
    '__ablaRuntimeHostAllocateGeneral',
    '__ablaRuntimeHostCollectionSweep',
    '__ablaRuntimeHostFreeUnlocked',
    '__ablaRuntimeHostHeapAllocate',
    '__ablaRuntimeHostHeapConsolidateMiss',
    '__ablaRuntimeHostHeapMergeForRoom',
    '__ablaRuntimeHostHeapPark',
    '__ablaRuntimeHostLazyStep',
  ],
  'array-cache': [
    '__ablaRuntimeWasmArrayCacheRefill',
    '__ablaRuntimeWasmArrayCachePromoteStopped',
    '__ablaRuntimeWasmArrayCacheRetire',
    '__ablaRuntimeWasmArrayCachePublishTrafficStopped',
  ],
  wasm: [
    '__ablaRuntimePlatformAllocateLayoutWithHeapLockHeld',
    '__ablaRuntimePlatformFreeWithHeapLockHeld',
    '__ablaRuntimeWasmMallocWithHeapLockHeld',
    '__ablaRuntimeWasmMallocFreeWithHeapLockHeld',
    '__ablaRuntimeWasmMemoryCollectMode',
  ],
};

// Collection entry points may consult environment configuration. Check
// initializer dependencies from the allocator and free entry points instead.
const collectionRoots = new Set([
  '__ablaRuntimeHostCollectionSweep',
  '__ablaRuntimeHostLazyStep',
  '__ablaRuntimeWasmMemoryCollectMode',
]);
const polls = new Set(['abla_runtime_memory_pressure', 'abla_runtime_memory_pressure_loop']);
const definition = /^define [^\n]*?@([\w.$-]+)\([^\n]*?\) #(\d+) \{\n(.*?)^\}/gms;
const call = /\b(?:call|invoke)\b[^\n]*?@([\w.$-]+)\(/g;
const globalReference = /@(abla_global_\d+_\d+)\b/g;
const globalWrite = /^ *store [^\n]+? %[-\w.$]+, ptr @(abla_global_\d+_\d+)\b|@llvm\.mem(?:cpy|move|set)[\w.]*\(ptr [^,\n]*?@(abla_global_\d+_\d+)\b/gm;
const sourceAttribute = /^attributes #(\d+) = \{[^\n]*?"abla.source"="([^"]+)"/gm;

function check(path, target) {
  const llvm = readFileSync(path, 'utf8');
  const attributes = new Map();
  for (const [, number, name] of llvm.matchAll(sourceAttribute)) {
    attributes.set(number, name.replace(/^__abla_module_[0-9a-f]+__/, ''));
  }

  const functions = new Map();
  const names = new Set();
  const runtimeGlobals = new Set();
  for (const [, symbol, number, body] of llvm.matchAll(definition)) {
    const name = attributes.get(number) ?? symbol;
    functions.set(symbol, { name, body });
    names.add(name);

    // Wasm can replay literal scalar stores in the bootstrap initializer.
    // Look for computed values and boxed copies in that initializer and its
    // split pieces. A reference to a computed global can make a foreign export
    // acquire a lazy initialization guard, even when LLVM later folds the
    // allocator call out of the export.
    if (name === '__bootstrap_globals' || name.startsWith('__bootstrap_globals_')) {
      for (const [, stored, copied] of body.matchAll(globalWrite)) {
        runtimeGlobals.add(stored ?? copied);
      }
    }
  }

  // Fast builds retain direct calls in the saved LLVM. Start at the allocator
  // bodies so the unlocked caller's own safe points are outside the search.
  const roots = new Set(rootsByTarget[target]);
  const missing = [...roots].filter(name => !names.has(name));
  if (missing.length) {
    return `missing heap lock test roots: ${missing.sort().join(', ')}`;
  }

  const pending = [];
  for (const [symbol, { name }] of functions) {
    if (roots.has(name)) pending.push({ symbol, chain: [name] });
  }
  const seenAllocator = new Set();
  const seenCollection = new Set();
  while (pending.length) {
    const { symbol, chain } = pending.pop();
    const checkGlobals = !collectionRoots.has(chain[0]);
    const seen = checkGlobals ? seenAllocator : seenCollection;
    if (seen.has(symbol)) continue;
    seen.add(symbol);

    const { body } = functions.get(symbol);
    if (checkGlobals) {
      for (const [, globalName] of body.matchAll(globalReference)) {
        if (runtimeGlobals.has(globalName)) {
          return `heap lock reaches a dynamically initialized global: ${[...chain, globalName].join(' -> ')}`;
        }
      }
    }
    for (const [, callee] of body.matchAll(call)) {
      if (polls.has(callee)) {
        return `heap lock reaches a GC poll: ${[...chain, callee].join(' -> ')}`;
      }
      const called = functions.get(callee);
      if (called) pending.push({ symbol: callee, chain: [...chain, called.name] });
    }
  }
  const reachable = new Set([...seenAllocator, ...seenCollection]);
  console.log(`heap lock polls: ${target} checked ${reachable.size} reachable functions`);
}

const [path, target] = process.argv.slice(2);
if (!path || !Object.hasOwn(rootsByTarget, target)) {
  console.error('usage: node tools/check-heap-lock-polls.mjs <llvm-ir> <native|wasm|array-cache>');
  process.exitCode = 1;
} else {
  const error = check(path, target);
  if (error) {
    console.error(`${path}: ${error}`);
    process.exitCode = 1;
  }
}
