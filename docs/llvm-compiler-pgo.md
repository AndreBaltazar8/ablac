# Linux x86-64 LLVM archives for the static compiler

This is an offline, opt-in build of the LLVM libraries for `src/orc_main_static.ab`.
It leaves the LLVM SDK, generic static archives, shared library and other targets
alone. The output contains native archives. Consumers pay no ThinLTO backend
cost. Use [the existing fork packaging](llvm-xtensa.md) for general clients.

## Inputs

* A local LLVM Git checkout containing the commit in `nix/llvm-fork.nix`.
  The script archives the required directories and verifies both local patches.
* This repository including Abla v0.2.105 in its Git object store and the
  unwrapped Linux x86-64 dynamic compiler release payload for that tag.
  Its SHA-256 is checked before execution. Use a host where the pinned Nix
  loader and libLLVM of that payload are present. No personal build output
  is part of the corpus.
* Put Clang, clang++, ld.lld, llvm-ar, llvm-ranlib, llvm-as and llvm-profdata
  23.1.3, CMake 4.1.2 and Ninja 1.12.1 on PATH. Use a working Clang resource
  directory with the matching compiler-rt profile runtime. Use the same
  libstdc++ and glibc toolchain, zlib, libffi and libxml2 headers and libraries
  as the Nix pin in `nix/nixpkgs.nix`. Expose the split development and library
  outputs via CMAKE_PREFIX_PATH if needed. The LLVM build also needs its
  normal build tools including Python 3, Git, patch, GNU tar, gzip and xz.
  Keep toolchain paths, flags and compression tools fixed for both builds.

## Build and qualify locally

Run from the repo root. Set `LLVM_REPO` and `SEED` to absolute local paths,
and `work` to a new directory without spaces. Build directories and output
directories below are relative to that work directory. All inputs stay local.

```bash
set -euo pipefail
recipe=tools/package-llvm-compiler-pgo.sh
"$recipe" prepare "$work" "$LLVM_REPO"
"$recipe" corpus "$work" "$SEED"
"$recipe" configure "$work" instrument instrument
"$recipe" build "$work" instrument 8
"$recipe" train "$work" instrument
```

The corpus comes from the fixed source revision and contains the compiler,
the text-rendering example and the collections example. Relative source roots
keep machine paths out of module names. Check the generated bitcode and
compiler pass list against `tools/llvm-compiler-pgo-corpus.sha256`. The two
small examples use internalization and O2. All three run through opt and llc.
The same configuration disables both LLVM logf128 feature probes and enables
fortified longjmp only in `CrashRecoveryContext.cpp` before training and profile use.
Global fortification would require glibc file I/O entry points such as
`__read_chk` and `__open_2`. The static runtime provides
`__longjmp_chk`, but has no `logf128` or plain `longjmp`.

Save `compiler.profdata.gz` and `profile.sha256` together with the toolchain
manifest. Pin the approved profile digest externally before reuse. Fresh
instrumentation counts may vary. Reproducibility starts from the same merged
profile. On reuse, run prepare and restore `profile.sha256` from the trusted
pin, then decompress into `$work/compiler.profdata` and verify the checksum
before configuring. Retrain on LLVM, patches, compiler, host ABI or feature
changes. Check instruction counts and output parity on each Abla release.

Each build can resume by repeating the build command after an interrupt.
After a stage finishes, its build tree can be discarded before starting the
next one. Preserve the source tree, profile, manifests and package outputs.

```bash
for build in one two; do
    "$recipe" configure "$work" "$build" use compiler.profdata
    "$recipe" build "$work" "$build" 8
    "$recipe" package "$work" "$build" "pkg-$build"
done
name=llvm-23.1.3-compiler-pgo-x86_64-linux
cmp "$work/pkg-one/$name.tar.xz" "$work/pkg-two/$name.tar.xz"
diff -r "$work/pkg-one/$name" "$work/pkg-two/$name"
```

Use a development shell with the patched LLVM and a compiler built from
this source tree. Verify the outer archive digest independently before
unpacking any distributed copy. The following subshell restricts the selected
archives to the compiler build and its tests. The directory marker enables
`--call-graph-profile-sort=none` only for this native x86-64 static compiler
link. Invoking `tools/static-llvm-env.sh` without an argument keeps the
existing generic archive selection.

```bash
(
    exports=$(tools/static-llvm-env.sh "$work/pkg-one/$name")
    eval "$exports"
    tools/build-static-compiler.sh build/ablac.bin build/ablac-pgo
    tools/test-llvm-compiler-pgo.sh build/ablac-pgo "$ABLA_LLVM_TOOLS" "$work/corpus/compiler.bc"
    ABLA_STATIC_LLD_OBJECT="$PWD/build/abla_lld_shim.o" tools/test-static-artifact.sh build/ablac-pgo
)
```

The smoke check starts the executable before replaying LLVM. Extra static
initializers from unrelated command-line drivers can otherwise hide a
duplicate option until startup. The optional third test argument runs the
six-round spill-order check on a large compiler input. Use a separate local
output directory for these tests if another compiler build is active.

## Release selection

The proposed asset is `llvm-23.1.3-compiler-pgo-x86_64-linux.tar.xz` under
`AndreBaltazar8/llvm-project` tag `llvm-23.1.3-compiler-pgo-1`. The release
workflow and the independent release check both run the x86-64 Linux
static compiler steps through `tools/with-compiler-llvm.sh`. It verifies
the pinned archive SHA-256 before extraction and the package manifest
before exporting the private library directory. Each invocation uses a
fresh temporary directory. Missing or corrupt downloads fail the step
even when the caller supplied generic archives. Keep the toolchain for
user programs on the ordinary LLVM package.
