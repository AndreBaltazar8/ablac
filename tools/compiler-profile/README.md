# Linux x86-64 static compiler profile

The checked-in profile is LLVM 23.1.3 IR instrumentation text. The map is the
set of instrumentable functions before optimization, with the control-flow
hash and counter count. The linked binary can discard some of them. The
manifest identifies the training inputs and pins the pass list and files.
The four inputs are the compiler, QR tool, PDF invoice and tour hello.
The HTTP server is held out.

## Full refresh

Run in the pinned Linux x86-64 development shell at a clean compiler revision.
Use the fixed dynamic compiler built at that revision. The second argument is
the directory containing local abla-qr and abla-pdf Git repositories with
the revisions in train.sh. Use a new directory for the output.

```bash
tools/compiler-profile/train.sh build/ablac.bin "$HOME/Desktop/projects" build/profile-candidate
```

This command uses the toolchain's existing LLVM, compiler-rt and static
libraries. Only the instrumented build changes the startup call. Linux
exits by syscall, so the training adapter invokes the freestanding profile
buffer writer before returning to that exit. Every successful training
process writes its own file. Both generation and use collect edge counts
only. Parallel builds can yield different counts. Rebuilds of a release use
the same committed text.

Inspect the changed keys and counts, verify the manifest, and repeat the
compiler size, hello, server, self-build and output checks before replacing
the three linux-x86_64 files together. Never include a raw or indexed
profile in a release. The training binary and its writer never enter the
normal compiler link.

## Deriving a release profile

The profiled entry requires a runtime payload. First run
`tools/compiler-profile/runtime.sh build/gate/stage2 build/orc-profile`
with the verified dynamic compiler from this source tree. It builds the
fast runtime in an empty private cache, keeps the transformed host, and
compiles the runtime bitcode with the pinned LLVM at O2 with PIC and
emulated TLS. The generated entry uses immutable native storage. Its
manifest covers the entry and the host template.

Use the same generated input for the static artifact and both self-builds.
The release check regenerates it from the independently compared dynamic
stage 2. A static pass never produces its own payload. The dynamic stages
and historical bootstrap routes do not import the generated entry.
The package reuses a host template from its seeded fast runtime.

Run `tools/compiler-profile/build.sh COMPILER OUTPUT` with the static
archives and real lld shim inputs selected by `tools/static-llvm-env.sh`.
Use the same invocation for every profiled self-build. Only the private opt
driver sees the profile. It verifies the pinned tools, pipeline and files,
generates the candidate map from the actual input bitcode and takes the
intersection with the original keys. Only records matching the function
name, hash and counter count survive. The driver leaves new and changed
functions unprofiled and never updates the checked-in files.

The retained records must carry at least 95% of the original sum of all
edge counters. This compares integer sums before rounding. A function
discarded by the training link has no counters and contributes zero.
The log counts all dropped keys and new names, shows the retained share
and lists up to ten dropped keys with the largest counts.

On Linux x86-64 the local release gate runs the same check after bootstrap.
To run it alone in the development shell, use
`tools/compiler-profile/check.sh build/gate/stage2`. It emits the static
compiler bitcode and checks the filtered profile without optimizing or
linking the static compiler. Below 95%, retrain with
`tools/compiler-profile/train.sh`. A toolchain or pipeline change also
requires checking the recipe and refreshing the pins.

The driver verifies a canonical text round trip and rejects opt diagnostics
and the automatic O1 fallback. A successful build logs the source revision,
input bitcode, map, training text, filtered profile and executable hashes.
The profile digest is independent of the training executable's build ID.
