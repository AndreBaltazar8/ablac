# The native heap's merge of parked blocks: what it costs and what did not help

The runtime's own heap on x86-64 Linux (`__ablaRuntimeHostHeap*` in `stdlib/abla/runtime/platform/host.ab`) parks a
freed small block on the free list of its size class. A later allocation of that class pops it.
`__ablaRuntimeHostHeapConsolidate` merges every parked block with its free neighbours and returns the result to the bins.
Two things start it:
- **The free path:** once the parked bytes reach `__ablaRuntimeHostHeapTrigger`, that is `4 × MergeAt`, the larger of 16 MiB
  and a quarter of the mapped chunks.
- **An allocation miss:** when nothing fits and `MergeAt` is parked, merge at most 2,048 parked blocks or 4 MiB plus the
  final block. Continue from the same size class on the next miss. Try the bins again and then the current chunk or a new
  mapping. If the OS refuses the mapping, merge the remaining parked blocks before retrying.

A miss batch leaves free pages in the bins for reuse. The full merge can also walk the large bin to discard pages, and
explicit trim still reclaims all eligible parked blocks.

## What it costs

These numbers predate bounded miss batches. They are from the #1204 runtime series: perf on one E-core (CPU 25), with the master compiler (4b9a923df) making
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

## Options for a cheaper merge (not yet chosen)

Each is bounded by the cold JSON profile above: Consolidate is 3.14% of the compile's cycles and 1.28% of its
instructions. Its cost is in cycles, so each option must be judged by cycles as well as by instructions. Before any of
them lands, the same measurement must show it, and the self-build's peak RSS must not grow.

### A. Keep the newest parked blocks of each class unmerged

Consolidate would leave the head of every class list parked, the most recent blocks up to a byte budget per class
(say a sixteenth of `MergeAt` spread over the classes in use), and merge only the rest.
- **What it recovers:** the merge-then-split churn. The newest blocks are the likeliest to be asked for again soon.
  Merged, they go to the bins, and the next allocations split them again: that churn is what the step from `2 ×` to
  `4 ×` saved (12.2 s → 11.1 s of self-build CPU). It does not make the walk cheaper: the head of a list is its
  warmest part (the sweep parked it last), and the cold tail is still walked.
- **Estimate:** at most the share of merged bytes re-split for the same class before the next merge. That share is
  not measured. Measure it first by counting, in one cold JSON build, merged blocks whose bytes FromBins hands out
  again for the class they came from. With a generous half of the merges being churn, it would be up to about 1.5%
  of cycles; with the walk unchanged, a quarter (about 0.8%) is more likely.
- **Risk:** the bytes kept parked are held from every other class, and RSS rises (the 16× trial's RSS +0.4% came from
  the same kind of holding).

### B. A batched merge that prefetches the neighbours

Consolidate would walk each list a batch at a time (say 16 blocks).
- **How:** pop the batch while prefetching each block's next header (`end - 8`, known once its own header is read).
  Then prefetch the header after that one, and only then merge the batch.
- **What it recovers:** the two neighbour misses, 17% + 17% of Consolidate's cycles. The list walk itself (45%) is a
  dependent chain that a prefetch cannot shorten.
- **Estimate:** at most 34% of 3.14%, about 1.1% of cycles. The neighbour lines are often shared with the next
  block's own data, so about half of that, 0.5%, is likely. Instructions rise slightly (the batch bookkeeping).
- **Risk:** low. It changes only Consolidate's loop, and the merged blocks and bins come out exactly as before. The
  existing heap tests cover it as they are (test-heap-allocator, test-heap-stress, and test-host-heap-misuse's double
  frees with __ablaRuntimeHostHeapVerify).
- **Tried, did not help.** There is no prefetch intrinsic (a new one needs the bootstrap seed to know it), so the walk ran
  four blocks ahead with plain reads instead. While it merged block 0, it read block 3's link, the header after block 2
  and the one after that for block 1, and kept what it read in a global nobody reads (commit
  352cf776b). It was measured against master 243d7b329, both compilers built by the same base package from the same
  tree:

  | | instructions | cycles | peak RSS |
  |---|---|---|---|
  | cold release JSON, median of 3 | +0.03% | +0.65% | flat (275 MB) |
  | compiler self-build, median of 3 | +0.02% | −1.3% (runs spread 796–860 G) | flat (1.99 GB) |
  | binary-trees 18 / perf-maps, median of 3 | +0.1% / +0.45% | −0.3% / +1.7% | flat |

  Consolidate's own share of a cold JSON build's cycles stayed the same: 1.60% before, 1.66% with the reads ahead (one
  build each; these self-built compilers link LLVM dynamically, hence less than the master package's 3.14% above). The
  misses did not overlap, so the reads only add work. A likely reason, not measured: a merge's body (bin removals and
  inserts, the release) is long enough to fill the out-of-order window, so the early reads never ran alongside it. Do not retry this without a real
  prefetch instruction, and measure Consolidate's own share before the whole build.

### C. Merge in address order, by a scan of the chunks (an alternative to A and B)

Consolidate would read the chunks from start to end: every header in turn, with a parked block already marked by
bit 2. It joins each run of parked and free blocks, and rebuilds the class lists (empty) and the bins from the runs.
- **What it recovers:** all three misses, because the scan is sequential and the hardware prefetcher follows it, and
  bins rebuilt in address order need no BinRemove. Live blocks are read too, but at about one header per 64 to 128
  bytes and in order.
- **Estimate:** up to the 80% of Consolidate's cycles that are misses, about 2.5%, less the scan of the live blocks:
  1 to 1.5% of cycles is likely. Instructions rise with the live blocks scanned, and fall again only if merges get
  rarer.
- **Risk:** the largest. The heap keeps no list of its chunks (a chunk is a mapping of its own), so it needs one, and
  bins rebuilt in address order change which free block serves a request. Fragmentation and RSS then need the whole
  runtime series, not one program.

### Suggested order

B was tried first, and it did not help (above). A comes next, after the churn count shows the re-split share is real.
C only if the list walk itself must go.

### A per-thread cache in front of the heap lock: did not help

A thread-local free list per small class (32 blocks, 128 KiB a thread, refilled 8 at a time, flushed on overflow and at
thread end) to skip the uncontended `lock cmpxchg` and `lock decq` per malloc and free made a cold, threaded JSON build
with the static compiler 1.2% worse in instructions (11.46 to 11.60 G, 3 runs, pinned) and 2.8% in cycles: LLVM frees
many blocks on threads other than the ones that allocated them, so every cache fills and flushes too often to pay for
its lookup and upkeep. Binary-trees is single-threaded and never takes the lock. The patch is archived;
do not retry it in this form.
