# The native heap's merge of parked blocks: what it costs and what did not help

The runtime's own heap on x86-64 Linux (`__ablaRuntimeHostHeap*` in `stdlib/abla/runtime/platform/host.ab`) parks a
freed small block on the free list of its size class. A later allocation of that class pops it.
`__ablaRuntimeHostHeapConsolidate` merges every parked block with its free neighbours and returns the result to the bins.
Two things start it:
- **The free path:** once the parked bytes reach `__ablaRuntimeHostHeapTrigger`, that is `4 × MergeAt`, the larger of 16 MiB
  and a quarter of the mapped chunks.
- **The allocation path:** when nothing fits and `MergeAt` is parked.

## What it costs

These numbers are from the #1204 runtime series: perf on one E-core (CPU 25), with the master compiler (4b9a923df) making
a cold release build of the tracker's JSON program.

- The heap is 9.9% of the compile's user instructions and 9.3% of its cycles. Consolidate alone is 3.1% of the cycles
  but 1.3% of the instructions: it is memory-bound.
- About 80% of Consolidate's cycles are three dependent cache misses per parked block:
  - the block's own header and link (the walk of a cold, scattered list), 45%;
  - the header of the block after it, 17%;
  - the header of the one after that, 17%.
- LBR call stacks: 2.58 of its 2.95% come from the free path (`__ablaRuntimeHostHeapFreeLocked`), during a collection's sweep.

## Tried: a later free-path trigger (did not help)

`__ablaRuntimeHostHeapTrigger = 16 × MergeAt` (64 MiB at least) instead of `4 ×`, measured against master 243d7b329:

| | instructions | cycles | peak RSS |
|---|---|---|---|
| cold release JSON, median of 3 | −0.05% | −0.54% | flat (279 MB) |
| compiler self-build | −0.21% | (not measured) | +0.4% (1.975 → 1.983 GB) |

It recovers about a sixth of Consolidate's cycles, and the compiler's peak goes up. Its comment above the trigger
records the earlier step, from `2 ×` to `4 ×`, which did pay: the self-build's CPU went from 12.2 s to 11.1 s. Merging
later does not make the merge itself cheaper: whichever path starts it, it walks the same cold lists. Do not retry a
larger factor.
