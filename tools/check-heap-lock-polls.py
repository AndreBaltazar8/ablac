"""Check emitted LLVM call paths through the locked allocator bodies."""

import re
import sys
from pathlib import Path


ROOTS = {
    "native": (
        "__ablaRuntimeHostAllocateGeneral",
        "__ablaRuntimeHostCollectionSweep",
        "__ablaRuntimeHostFreeUnlocked",
        "__ablaRuntimeHostHeapAllocate",
        "__ablaRuntimeHostHeapFreeLocked",
        "__ablaRuntimeHostLazyStep",
    ),
    "array-cache": (
        "__ablaRuntimeWasmArrayCacheRefill",
        "__ablaRuntimeWasmArrayCachePromoteStopped",
        "__ablaRuntimeWasmArrayCacheRetire",
        "__ablaRuntimeWasmArrayCachePublishTrafficStopped",
    ),
    "wasm": (
        "__ablaRuntimePlatformAllocateLayoutWithHeapLockHeld",
        "__ablaRuntimePlatformFreeWithHeapLockHeld",
        "__ablaRuntimeWasmMallocWithHeapLockHeld",
        "__ablaRuntimeWasmMallocFreeWithHeapLockHeld",
        "__ablaRuntimeWasmMemoryCollectMode",
    ),
}
POLLS = {"abla_runtime_memory_pressure", "abla_runtime_memory_pressure_loop"}
DEFINITION = re.compile(r'^define [^\n]*?@([\w.$-]+)\([^\n]*?\) #(\d+) \{\n(.*?)^}', re.M | re.S)
CALL = re.compile(r'\b(?:call|invoke)\b[^\n]*?@([\w.$-]+)\(')
SOURCE_ATTRIBUTE = re.compile(r'^attributes #(\d+) = \{[^\n]*?"abla.source"="([^"]+)"', re.M)


def source_name(name):
    return re.sub(r"^__abla_module_[0-9a-f]+__", "", name)


def check(path, target):
    llvm = path.read_text()
    attributes = {number: source_name(name) for number, name in SOURCE_ATTRIBUTE.findall(llvm)}
    functions = {
        symbol: (attributes.get(number, symbol), CALL.findall(body))
        for symbol, number, body in DEFINITION.findall(llvm)
    }
    # Fast builds retain direct calls in the saved LLVM. Start at the allocator
    # bodies so the unlocked caller's own safe points are outside the search.
    roots = ROOTS[target]
    missing = set(roots) - {name for name, calls in functions.values()}
    if missing:
        raise SystemExit(f"{path}: missing heap lock test roots: {', '.join(sorted(missing))}")

    pending = [(symbol, (name,)) for symbol, (name, calls) in functions.items() if name in roots]
    seen = set()
    while pending:
        symbol, chain = pending.pop()
        if symbol in seen:
            continue
        seen.add(symbol)
        name, calls = functions[symbol]
        for callee in calls:
            if callee in POLLS:
                raise SystemExit(f"{path}: heap lock reaches a GC poll: {' -> '.join((*chain, callee))}")
            if callee in functions and callee not in seen:
                pending.append((callee, (*chain, functions[callee][0])))
    print(f"heap lock polls: {target} checked {len(seen)} reachable functions")


if __name__ == "__main__":
    check(Path(sys.argv[1]), sys.argv[2])
