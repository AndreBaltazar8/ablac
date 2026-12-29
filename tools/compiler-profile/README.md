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
