"""Check emitted LLVM call and global references from the locked allocator bodies."""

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
# Collection entry points may consult environment configuration. Check
# initializer dependencies from the allocator and free entry points instead.
COLLECTION_ROOTS = {
    "__ablaRuntimeHostCollectionSweep",
    "__ablaRuntimeHostLazyStep",
    "__ablaRuntimeWasmMemoryCollectMode",
}
POLLS = {"abla_runtime_memory_pressure", "abla_runtime_memory_pressure_loop"}
DEFINITION = re.compile(r'^define [^\n]*?@([\w.$-]+)\([^\n]*?\) #(\d+) \{\n(.*?)^}', re.M | re.S)
CALL = re.compile(r'\b(?:call|invoke)\b[^\n]*?@([\w.$-]+)\(')
GLOBAL = r"abla_global_\d+_\d+"
GLOBAL_REFERENCE = re.compile(r"@(" + GLOBAL + r")\b")
GLOBAL_WRITE = re.compile(
    r"^ *store [^\n]+? %[-\w.$]+, ptr @(" + GLOBAL + r")\b"
    r"|@llvm\.mem(?:cpy|move|set)[\w.]*\(ptr [^,\n]*?@(" + GLOBAL + r")\b",
    re.M,
)
SOURCE_ATTRIBUTE = re.compile(r'^attributes #(\d+) = \{[^\n]*?"abla.source"="([^"]+)"', re.M)


def source_name(name):
    return re.sub(r"^__abla_module_[0-9a-f]+__", "", name)


def check(path, target):
    llvm = path.read_text()
    attributes = {number: source_name(name) for number, name in SOURCE_ATTRIBUTE.findall(llvm)}
    functions = {
        symbol: (attributes.get(number, symbol), body)
        for symbol, number, body in DEFINITION.findall(llvm)
    }
    # Wasm can replay literal scalar stores in the bootstrap initializer.
    # Look for computed values and boxed copies in that initializer and its
    # split pieces. A reference to a computed global can make a foreign export
    # acquire a lazy initialization guard, even when LLVM later folds the
    # allocator call out of the export.
    runtime_globals = {
        stored or copied
        for name, body in functions.values()
        if name == "__bootstrap_globals" or name.startswith("__bootstrap_globals_")
        for stored, copied in GLOBAL_WRITE.findall(body)
    }
    # Fast builds retain direct calls in the saved LLVM. Start at the allocator
    # bodies so the unlocked caller's own safe points are outside the search.
    roots = ROOTS[target]
    missing = set(roots) - {name for name, _ in functions.values()}
    if missing:
        raise SystemExit(f"{path}: missing heap lock test roots: {', '.join(sorted(missing))}")

    pending = [(symbol, (name,)) for symbol, (name, _) in functions.items() if name in roots]
    seen = set()
    while pending:
        symbol, chain = pending.pop()
        check_globals = chain[0] not in COLLECTION_ROOTS
        visit = (symbol, check_globals)
        if visit in seen:
            continue
        seen.add(visit)
        _, body = functions[symbol]
        for global_name in GLOBAL_REFERENCE.findall(body):
            if check_globals and global_name in runtime_globals:
                path_to_global = " -> ".join((*chain, global_name))
                raise SystemExit(f"{path}: heap lock reaches a dynamically initialized global: {path_to_global}")
        for callee in CALL.findall(body):
            if callee in POLLS:
                raise SystemExit(f"{path}: heap lock reaches a GC poll: {' -> '.join((*chain, callee))}")
            if callee in functions:
                pending.append((callee, (*chain, functions[callee][0])))
    print(f"heap lock polls: {target} checked {len({symbol for symbol, _ in seen})} reachable functions")


if __name__ == "__main__":
    check(Path(sys.argv[1]), sys.argv[2])
