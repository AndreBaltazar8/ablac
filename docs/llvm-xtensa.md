# The Xtensa LLVM

## What a release gives you, and what it does not

A released toolchain (v0.2.49 or later) builds Xtensa code once its optional companion is installed. Nothing else from
the Nix shell is needed:

```sh
<toolchain>/bin/abla-install-xtensa --version 23.1.3-2     # a verified download, once per toolchain
ABLA_ESP_CPU=esp32s3 <toolchain>/bin/ablac build main.ab -o main.o \
    --target-triple xtensa-esp-unknown-elf --object-format elf --emit object
```

Without the companion that build stops with `E_XTENSA_LLVM_MISSING`, which names the installer. **The result is a
relocatable ELF object (and its `.ll`, `.abi.json` and `.xtensa-tools.json`), not a firmware image.** What still comes
from outside Abla, and from the ESP SDK, even with a release and the companion:

- **Linking.** The companion has no Xtensa LLD, and `ablac` does not run a linker for Xtensa. The object is linked by the
  SDK's GNU linker with its linker scripts, startup files and libraries.
- **Boot and vector assembly.** A program that carries the SDK's boot/vector layout markers (`WindowVectors`,
  `ABLA_XTENSA_*`) needs the SDK's GNU assembler; the build refuses it with `E_XTENSA_EXTERNAL_ASSEMBLER`.
- **Flashing, partitions, the ESP-IDF components** (Wi-Fi, FreeRTOS, drivers) and a C compiler for any C glue.

So a release alone is enough to compile Abla modules for ESP32 to objects, and to check that they build. Producing a
board image still needs ESP-IDF, as in abla-embedded. Each release's job installs the published companion into the
packaged toolchain and builds Xtensa objects with it (`tools/test-release-xtensa.sh`), so this path is tested for the
archive that ships.

Abla's ESP32 work needs LLVM's experimental Xtensa backend and the patches in
`nix/llvm-xtensa-*.patch`. A full LLVM build can take over an hour, so x86_64 Linux
uses a build made once by hand and published as a GitHub release of the fork
[AndreBaltazar8/llvm-project](https://github.com/AndreBaltazar8/llvm-project),
branch `abla/xtensa-23.1.3`: upstream's `llvmorg-23.1.3` with each patch as a commit.
Ordinary CI and Abla releases never compile LLVM. The separate manual companion
workflow described below is the exception; it runs only when a maintainer
explicitly requests a new companion.

`shell.nix` picks:

| Where | LLVM |
| --- | --- |
| x86_64 Linux | `nix/llvm-prebuilt.nix`: fetches the release by URL and sha256 |
| x86_64 Linux, `ABLA_NIX_LLVM_SOURCE=1` or changed patches | `nix/llvm.nix`: builds nixpkgs' LLVM with the patches |
| Other Nix hosts | `nix/llvm.nix` locally; off when `CI` is set |
| `ABLA_NIX_XTENSA=0` | nixpkgs' LLVM, without Xtensa |

`nix/llvm-prebuilt.nix` records a hash of the patches it was built with. If they
change, a local shell builds from source, so the patches being worked on are the
ones in use, and a CI shell stops with an error rather than build for an hour.

macOS doesn't use `shell.nix`: its jobs use the pinned, patched LLVM of `tools/llvm-macos-pins.sh`, without the
private Xtensa patches. The packaged Linux toolchain likewise uses the patched LLVM without the Xtensa backend. The Nix-built library
requires newer glibc interfaces, including GLIBC_2.44; changing its RPATH is not
enough to use it on Ubuntu 22.04. See the measured
[portability study](design/xtensa-release-feasibility.md).

## Optional portable companion

André chose a separately versioned, optional download. It does not go into every
Abla release or replace the parent LLVM or Clang. Revisions
[23.1.3-1](https://github.com/AndreBaltazar8/llvm-project/releases/tag/abla-xtensa-llvm-23.1.3-1)
and [23.1.3-2](https://github.com/AndreBaltazar8/llvm-project/releases/tag/abla-xtensa-llvm-23.1.3-2)
are published for all three hosts, and explicit verified installation is implemented.
23.1.3-2 is the default: it adds the scavenger's emergency slot for frames from 128 bytes (23.1.3-1's `llc` aborted on
some functions); the catalog keeps -1 so existing installs still verify.
The compiler routes Xtensa through that installed cohort from v0.2.49 on; releases up to
v0.2.48 still require the older Nix setup. The routing change's validation is
tracked in the [design and evidence](design/xtensa-companion.md).

The private cohort is `opt`, `llc` and `libLLVM`, with the Xtensa backend, for
x86_64 Linux and native arm64/Intel macOS. Linux builds against glibc 2.35 and
carries its private C++/GCC/zlib dependencies, not a libc or loader. The Macs use
Apple Clang, loader-relative private LLVM and ad-hoc signing. Configuring a
macOS deployment target is not the same as testing on that OS version; the
workflow tests on macOS 15.

There are two distinct artifact families:

- `llvm-23.1.3-xtensa-N`: the existing Nix outputs, selected by
  `nix/llvm-prebuilt.nix`, with their store-path rewrite metadata.
- `abla-xtensa-llvm-23.1.3-R-<platform>.tar.gz`: the optional portable `opt`/`llc`
  companion, with its private libraries, licenses, versioned manifest and
  per-file SHA-256 hashes. It is not a drop-in Nix archive.

Its scope is to replace the Nix requirement for **Abla code generation only**.
It does not replace the ESP SDK, GNU linker, startup files, target libraries or
GNU-as orchestration for boot/vector assembly. This fork has no Xtensa LLD
backend. No Abla build downloads a companion implicitly.

### Explicit installation

The packaged installer is native. It bounds compressed archives at 512 MiB
and unpacked data at 1 GiB. Use the packaged `bin/abla-install-xtensa` command.

From a packaged toolchain use its absolute path, without adding the companion's
`bin` directory to `PATH`:

```sh
/path/to/abla-toolchain/bin/abla-install-xtensa --version 23.1.3-2
/path/to/abla-toolchain/bin/abla-install-xtensa --verify
```

If a connection or TLS handshake fails or the transfer is interrupted, the
installer retries up to twice within the original 30 seconds. Each retry
starts with an empty file. A refused certificate, an HTTP error, a size
limit or a hash mismatch stops the download without a retry.

HTTP proxies are not supported. If `HTTPS_PROXY`, `https_proxy` or `ALL_PROXY`
is set, download the host archive by other means and add
`--archive /path/to/the-host-archive.tar.gz`. The
archive still has to match the checked-in catalog. Installation never changes
Clang, the parent LLVM, or the compiler binary. The compiler routes Xtensa through the selected companion from
v0.2.49 on. Releases through v0.2.48 predate that routing: installing it alone does not add
Xtensa support to those older compiler binaries. The v0.2.49 migration wording is in TODO.md.

The catalog is `tools/xtensa-companions.json`, also shipped under
`share/abla/xtensa-companions.json`. It pins the archive URL and SHA-256 and the
raw per-archive manifest SHA-256 for each host. CI compares those pins with the
fork's published `.sha256` files and combined manifest; it downloads only this
small metadata, never LLVM sources or companion archives on a normal CI run.
A separate manually dispatched installer probe runs the real tools on all three
hosts and compares their output with the frozen Nix reference.

The installer hashes the entire archive before extracting it, rejects links and
special files, limits compressed and unpacked sizes, and checks the exact file
set and every file's SHA-256 before running a helper. It installs a read-only
revision under `lib/abla/xtensa-llvm/23.1.3-2` and atomically selects it with the
relative `current` symlink. Old revisions remain intact. A failed install keeps
the old selection; reinstalling the same revision fully verifies it first.

Every install, activation and explicit `--verify` rehashes **all** files. A
changed library with the same size and modification time fails that next full
check, and changing its manifest cannot bypass the catalog's pinned manifest
hash. This is not a promise to hash libraries on every build: compiler
routing uses the selected immutable revision's manifest and file
identity in its cache key. After copying or restoring a toolchain, run
`--verify` before using it. Read-only file modes guard accidental writes, not a
malicious owner who can replace the installer, catalog or compiler themselves.

### Target-local selection

For an `xtensa-*` LLVM triple, the source compiler resolves the cohort once,
before frontend work or a cache lookup. A packaged compiler finds
`lib/abla/xtensa-llvm/current` relative to its actual running image. It resolves
that link to one immutable revision and keeps the same selection for both
optimization and object generation, including the cache identity. An explicit
`ABLA_XTENSA_LLVM_ROOT` selects another manifested cohort. No build downloads
tools, loads its private LLVM into the parent, or changes global `PATH`.
Native, Wasm, RISC-V and other target selection stays unchanged.

The Nix shell describes its already-selected patched LLVM in a small immutable
store manifest and supplies that root through `ABLA_XTENSA_LLVM_ROOT` (an
explicit existing value wins). This metadata derivation does not compile LLVM;
the existing patch/pin/source-build policy is unchanged. A shell without Xtensa
does not set the variable. Nix helpers and libraries stay in their immutable
store outputs rather than being copied into a portable installation.

The compiler validates schema, host, LLVM major compatibility, file presence,
permissions and identities. It invokes the selected tools' `--version` before
using them. Missing or invalid cohorts produce `E_XTENSA_LLVM_*` diagnostics,
even if the object cache is warm. The selected manifest bytes and every listed
file's resolved path, size and nanosecond revision join the cache key; library
changes therefore invalidate objects without relying on `opt --version`.
This is the fast identity check described above, not per-build content hashing.

| Setting | Default | Meaning |
| --- | --- | --- |
| `ABLA_ESP_CPU` | `esp32` | `esp32`, `esp32s2`, or `esp32s3`; S3 uses LLVM's `esp32` with `-dfpaccel` |
| `ABLA_XTENSA_FEATURES` | empty | Extra LLVM features, a comma-separated `+name,-name` list; appended after CPU defaults and included in the cache identity. Spaces and empty elements are rejected with `E_XTENSA_FEATURES`. For QEMU CPUs without high multiply use `-mul32high`. |
| `ABLA_XTENSA_DIRECT_CALLS` | `1` | Enable the patched direct CALL8 lowering |
| `ABLA_XTENSA_NARROW_BRANCHES` | `1` | Enable proven-in-range narrow branches |
| `ABLA_XTENSA_TEXT_LITERALS` | `0` | Put literal pools in each function's text section |

CPU/features reach both opt and llc. Xtensa always uses static relocation and
function/data sections, including `--fast`. All resolved settings join the cache
identity. A RISC-V ESP CPU with an Xtensa triple is an `E_XTENSA_CPU` error.

Retained `ABLA_XTENSA_*` or `WindowVectors` layout markers require the ESP SDK's
GNU-as preparation and produce `E_XTENSA_EXTERNAL_ASSEMBLER`, rather than silently
being treated as LLVM-assembler comments. The check follows optimization so dead
helpers do not constrain an ordinary module. This companion does not implement
the SDK's boot/vector assembly step; that boundary needs framework orchestration.

### Building a companion (maintainers)

The only source-building workflow is the fork's
[manual companion workflow](https://github.com/AndreBaltazar8/llvm-project/blob/main/.github/workflows/abla-xtensa-companion.yml).
It is not called by `ci.yml` or `release.yml`. Its config pins the fork commit
and source archive checksum. Run it after LLVM or its patches change, with a
new companion revision; never overwrite a published version.

```sh
gh workflow run abla-xtensa-companion.yml -R AndreBaltazar8/llvm-project \
    -f revision=1 -F publish=false
```

Review all three host builds, relocation and the clean Ubuntu 22.04 check,
sizes and timings, and the frozen assembly digest before requesting a
`publish=true` run. The Linux helper must run without the source build's GCC
installation; both Mac architectures run natively. The optional publisher
requires every gate to pass and is designed to create a draft with all
archives/checksums, then publish without changing the fork's latest-release
marker. In this fork, the tested `GITHUB_TOKEN` with Contents: write returns
HTTP 403 at release creation, even with the source tag already present.
Revision 1 was therefore published from the verified artifacts using the
owner's token: draft first, then undraft with `--latest=false`. Future releases
need explicitly approved owner credentials or the same manual publishing step;
no owner token is stored in this repository. Failed or already-used versions
are not overwritten.

The release includes per-archive `.sha256`, `SHA256SUMS` and a combined
`manifest.json`. The installer catalog pins the archive and manifest hashes
in one checked-in table and checks them against the published metadata in CI.
Installation and full integrity verification remain explicit actions, separate
from compilation.

## Adding a patch

1. Write it against `llvm/` as `nix/llvm-xtensa-<name>.patch`, add it to
   `nix/llvm.nix` (and `nix/llvm-fork.nix`) and to `patchFiles` in `nix/llvm-prebuilt.nix`, and develop with
   the local shell, which builds from source once the patches differ.
2. Commit the same change on the fork's branch: `git apply --directory=llvm <patch>`.
3. Point `commit` and `sha256` in `nix/llvm-fork.nix` at it
   (`nix-prefetch-url --unpack <archive url>`).
4. For the Nix artifact, run
   `tools/package-llvm-xtensa.sh llvm-23.1.3-xtensa-<n+1> <directory>`
   on this kind of machine, not on CI. It writes two archives: the LLVM (`llvm-23.1.3-xtensa-<n+1>-x86_64-linux`) and the static
   archives of the same build (`-static-x86_64-linux`: libLLVM*.a for the static compiler, `staticLibs` in `nix/llvm-prebuilt.nix`).
   Not every patch is Xtensa: `nix/llvm-instcombine-fdiv-zero.patch` is llvm-project #202482, a fix made after 23.1.3, and
   `nix/llvm-hoist-spills-order.patch` keeps two builds of one input identical (llvm-project #249883, not yet fixed upstream).
5. Compare the new `llc` with the source-built one on Xtensa code, and check the
   archive's contents for local paths and keys.
6. `gh release create` the archives and their `.sha256` files on the fork, tagged
   `llvm-23.1.3-xtensa-<n+1>` at the branch's commit.
7. Update `tag`, `sha256` and `patchesSha256` in `nix/llvm-prebuilt.nix`. Moving to a
   new LLVM or nixpkgs repeats this with a new branch.
8. For a portable companion, update the fork workflow's pinned source commit and
   archive checksum, use a new companion revision, and review all three dry-run
   results before publishing. Update a frozen assembly digest only after
   comparing the new source build with the intended reference; do not merely
   replace a failing golden value. Pin the published archive and manifest
   checksums in Abla's catalog and run its live metadata check.

The portable companion has its own revision and release workflow; updating the
Nix pin does not publish a companion: a patch reaches the portable companion only through a new companion revision.

### Source compiler routing and firmware density

The source compiler chooses the installed companion only for Xtensa. The
parent LLVM and Clang remain selected for other targets. In a Nix development
shell, a manifested store cohort supplies the same explicit selection; an
`ABLA_XTENSA_LLVM_ROOT` override wins. The ESP32 CPU defaults to `esp32`;
`ABLA_ESP_CPU=esp32s2` and `esp32s3` select the existing SDK-compatible settings.
Xtensa uses static relocation and function/data sections in both fast and
optimized modes.

The companion's current backend does not select all the SDK's density forms,
even with `+density`. An isolated compiled stage mirrors the SDK narrowing
transform, preserves verbatim inline assembly, and sets literal alignment in
assembly before object emission. It uses the same selected private llc for
assembly, requires no production Python, and never invokes objcopy.
`ABLA_XTENSA_NARROW=0` disables this additional density rewriting; it keeps
literal placement/alignment repair and the backend's own existing narrow forms. A successful CLI build records stage/version,
options and selected tool identities in `<output>.xtensa-tools.json`, also on
cache hits. These settings enter the cache identity.

`ABLA_XTENSA_DIRECT_CALLS`, `ABLA_XTENSA_NARROW_BRANCHES` and
`ABLA_XTENSA_TEXT_LITERALS` retain the SDK defaults 1, 1 and 0, respectively.
`ABLA_ESP_KEEP_UNWIND=1` opts into retaining unwind directives; otherwise
freestanding functions are nounwind and no unwind-table stripping is needed.
Unsupported integrated-assembler CFI remains an explicit build failure.
Live SDK boot/vector layout markers produce `E_XTENSA_EXTERNAL_ASSEMBLER`;
those paths still need the SDK's GNU-as orchestration. Ordinary code generation
and the real package-import memory gate are tested separately from that SDK
boundary. Source routing and downstream gates passed, and the routing is in v0.2.49 and later. The installed-toolchain
build is checked by each release's job (`tools/test-release-xtensa.sh`) and by the manual stock-parent probes in CI.
