# Abla

Abla is an experimental programming language whose mission is to **make
compile time as important as runtime**.

Complex systems often begin with simple application code supported by complex
generators, build scripts, and framework tooling written in other languages.
Abla explores a different model: ordinary language code can also run during
compilation, build constant values, inspect the program being compiled, and
request validated program transformations.

The long-term vision extends the same model from compilation into execution,
allowing programs to be deliberately inspected, extended, and replaced across
their lifecycle. This is powerful, advanced functionality rather than a goal of
being a beginner-oriented language. Kotlin strongly influenced the surface
syntax, but the language remains free to evolve while it is experimental.

`ablac` is a clean-room implementation of the original Abla prototype. The
compiler is written entirely in Abla, alongside its runtime, standard library,
and compatibility tests derived from the public behavior of the prototype.

## Status

Abla is pre-release software under active compiler and language development.
It is not ready for production use, and syntax, APIs, bootstrap stages, and
toolchain behavior may change before a stable release.

The current engineering state and known blockers are recorded in
[docs/status.md](docs/status.md). A release candidate must pass the clean
bootstrap, fixed-point, native conformance, cache, ownership, and libc-free
gates listed there.

## Example

The `#` prefix evaluates an expression during compilation. The result becomes a
normal value in the generated program:

```abla
fun square(value: int): int = value * value

compile fun compileAdd(left: int, right: int): int = left + right

fun main: int {
    val generated = #square(6)
    generated + #compileAdd(2, 2)
}
```

Both compile-time expressions are evaluated by the compiler, so `main` returns
`40`. Compile-time execution uses the same checked language model as runtime
execution and is subject to explicit capabilities and resource limits.

Abla also supports library-provided compile-time subparsers. For example, JSON
can be constructed in either phase with the same source form:

```abla
import "abla/json"
fun main: int {
    val frozen = #$json {"number": 20, "name": "abla"}
    val runtime = $json {"number": 20}
    frozen.getInt("number") + runtime.getInt("number")
}
```

## Install

Download the toolchain for your machine from the [latest release](https://github.com/AndreBaltazar8/ablac/releases/latest),
check it, unpack it and put its `bin` on `PATH`. To move it later, move the whole folder.

**Linux** (x86-64; it needs no C library or other tools):

```sh
name=abla-toolchain-x86_64-linux
url=https://github.com/AndreBaltazar8/ablac/releases/latest/download
curl -fLO "$url/$name.tar.gz" -fLO "$url/$name.tar.gz.sha256"
sha256sum -c "$name.tar.gz.sha256"
mkdir -p ~/.local/share
tar -xzf "$name.tar.gz" -C ~/.local/share
export PATH="$HOME/.local/share/$name/bin:$PATH"
```

**macOS** (it needs the macOS SDK, which Apple's Command Line Tools bring: `xcode-select --install`):

```sh
name=abla-toolchain-arm64-macos   # on an Intel Mac: abla-toolchain-x86_64-macos
url=https://github.com/AndreBaltazar8/ablac/releases/latest/download
curl -fLO "$url/$name.tar.gz" -fLO "$url/$name.tar.gz.sha256"
shasum -a 256 -c "$name.tar.gz.sha256"
mkdir -p ~/.local/share
tar -xzf "$name.tar.gz" -C ~/.local/share
export PATH="$HOME/.local/share/$name/bin:$PATH"
```

To keep it on `PATH`, add the last line to your shell's startup file (`~/.bashrc`, `~/.zshrc`) with the folder's name in place of `$name`.

**Windows** (x86-64, in PowerShell; it needs no Visual Studio or SDK):

```powershell
$name = 'abla-toolchain-x86_64-windows'
$url = 'https://github.com/AndreBaltazar8/ablac/releases/latest/download'
curl.exe -fLO "$url/$name.zip" -fLO "$url/$name.zip.sha256"
(Get-FileHash "$name.zip").Hash -eq (-split (Get-Content "$name.zip.sha256"))[0]   # must say True
Expand-Archive "$name.zip" "$HOME\abla"
$bin = "$HOME\abla\$name\bin"
[Environment]::SetEnvironmentVariable('Path', "$bin;" + [Environment]::GetEnvironmentVariable('Path', 'User'), 'User')
$env:Path = "$bin;$env:Path"
```

On Windows ARM64 the archive is `ablac-windows-arm64.zip` and its folder `abla-toolchain-aarch64-windows`.

Then, on any of them, make a project and run it:

```sh
ablac new hello-app
cd hello-app
ablac run
```

It prints `Hello, Abla!`. `ablac run --watch` runs it again in place as you save, for as long as the program is running.
The [tour](docs/tour/README.md) is the next step. Every release is also signed: [checking a download](docs/security.md#releases).

## GitHub Actions

Use [`setup-abla`](https://github.com/AndreBaltazar8/setup-abla) to install a
checksum-verified released toolchain without rebuilding the compiler in every
workflow:

```yaml
steps:
  - uses: actions/checkout@v6
  - uses: AndreBaltazar8/setup-abla@v1
    with:
      version: '0.2.118'
  - run: ablac build app.ab -o build/app
```

The action supports Linux x86-64, both Apple Silicon and Intel macOS, and Windows x86-64 (from v0.2.68) and
ARM64 (from v0.2.69) runners, where the toolchain is one `ablac.exe` with
`llvm-objcopy.exe` beside it and needs no Visual Studio or SDK. Pin it
to a full commit SHA when an immutable action reference is required.

The Linux toolchain archive, `abla-toolchain-x86_64-linux`, is statically linked from v0.2.66: the
static compiler, the standard library and runtime, compiler-rt's builtins and the Xtensa installer, with no
`libLLVM.so`, no loader and no external LLVM tools. It needs no C library on the host and runs with an empty
`PATH`. The programs it builds need no libc at all unless they bring a C library (docs/toolchain.md). The
standalone `ablac-x86_64-linux` release binary is the same statically linked compiler (a static-pie
executable whose self-build is a fixpoint, which the release checks) and the bootstrap compiler. It has no
`dlopen`: compile-time `nativeLibraries` need the dynamic compiler, shipped as an opt-in asset (the only Linux compiler that can run them, and the release's stage 2 reproducibility proof):
`ablac-dynamic-x86_64-linux` (it names a Nix-store dynamic loader and finds libLLVM
through Nix-store RUNPATH entries, so it runs only where those store paths exist, and is the byte-reproducible
one) and as the `abla-toolchain-dynamic-x86_64-linux` archive. That archive bundles Abla's patched LLVM tools
and needs glibc 2.35 or later (Ubuntu 22.04, Debian 12; RHEL 9 and its rebuilds work although their glibc is
2.34, which carries the one 2.35 interface the bundled libgcc_s asks for; an upstream 2.34, as in Fedora 35,
does not run it).
The optional Xtensa companion is installed explicitly with the packaged native
`bin/abla-install-xtensa --version 23.1.3-2`. It does not support HTTP proxies;
use `--archive PATH` with an archive downloaded by other means when needed.
See [Xtensa installation](docs/llvm-xtensa.md#explicit-installation). With the companion a release builds Xtensa
objects (`--target-triple xtensa-esp-unknown-elf --emit object`); linking them, boot/vector assembly and flashing still
need the ESP SDK ([what a release gives you](docs/llvm-xtensa.md#what-a-release-gives-you-and-what-it-does-not)).

Current macOS release archives bundle the patched LLVM and LLD used by the
compiler. Use the included `bin/ablac` launcher so `opt` writes bitcode that the
compiler's libLLVM can read. Older archives using Homebrew LLVM need
`brew install llvm@23 lld@23`. For Wasm, install `binaryen`.

## Development

On Linux, the development shell pins nixpkgs and the native LLVM 23 toolchain.
Install Nix, then enter the environment and build the compiler:

```sh
nix-shell
make
```

On a Mac, install Homebrew LLVM without enabling a blanket package
upgrade, then build directly from the normal shell:

```sh
HOMEBREW_NO_AUTO_UPDATE=1 brew install llvm@23 lld@23
make
```

Install `openssl@3` as well when running the TLS interop tests.

The macOS host supports Intel and Apple Silicon. `make` downloads the pinned
bootstrap compiler, rebuilds the current Abla sources as a native Mach-O
executable for LLVM's detected host triple, and uses Homebrew LLVM for native
object emission and ORC execution. Each host uses its native compiler artifact
of the release `tools/bootstrap-compiler.sh` pins; no Intel translation is involved on Apple Silicon.
`build/ablac` puts the tools of the LLVM `build/ablac.bin` links first on PATH
(`ABLA_LLVM` and `ABLA_LLD` name other prefixes), and the rebuilds run through it.
Run `tools/test-macos-host.sh build/ablac` for the focused native host gate.

Linux can also emit and link both macOS architectures. Point
`ABLA_MACOS_SDK` at an extracted Apple SDK and use the repository helper; it
derives target-library `.tbd` stubs from the pinned LLVM/OpenSSL ABIs and
links with LLVM's Mach-O linker:

```sh
ABLA_MACOS_SDK=/path/to/MacOSX.sdk \
  tools/build-macos-from-linux.sh \
  build/ablac src/orc_main.ab build/release/ablac
```

The produced compiler binaries load Homebrew `llvm@23`. The helper creates
ignored files under `build/` and leaves the SDK untouched.

Run the ordinary test suite with:

```sh
make test
```

It runs the suite's test scripts several at a time (`tools/run-tests.sh`):
as many as the machine has CPUs, `JOBS=4 make test` for fewer, and none
starts while free memory is under 25% (`RUN_TESTS_MIN_FREE`). Each script
writes its log to `build/test-results/suite/<n>.log`; `results.tsv` there
lists every script's exit status and time. `make test-serial` runs the same
scripts one after another. Scripts in `tools/test-fast-builds.txt` build at `--fast`
here; `make test-full`, which a release must pass, builds them for release.

The `abla/math/v8` test compares results with digests recorded using Node
22.14.0 (V8 `12.4.254.21-node.22`). It uses `MATH_V8_NODE` if set, otherwise
`node` on `PATH`. If neither is available, the test is skipped.
Mach-O math checks need a macOS SDK; without `ABLA_MACOS_SDK`, Linux checks
ELF locally and the macOS release jobs check both Mach-O architectures.

The self-hosted conformance part of the suite is scheduled by
[`abla-testrunner`](https://github.com/AndreBaltazar8/abla-testrunner),
pinned as a git submodule at
`tools/abla-test-driver/vendor/abla-testrunner`. `make test` initializes that
checkout, or clones the locked revision when the tree has no git metadata,
then writes package lock markers so the offline build can use it. A dirty
submodule working tree is rejected. Clone with `--recurse-submodules`, or let
the prepare step initialize the submodule. Override its concurrency on a
smaller machine with `ABLA_TEST_JOBS=4 make test`.

The complete test and fixed-point gate is substantially heavier. Each compiler
worker is bounded to 4 GiB; aggregate pressure depends on the selected job
count:

```sh
make check
```

The build has one compiler and a deliberately small target surface:

```sh
make bootstrap     # fetch and verify the pinned published host compiler
make ablac         # rebuild build/ablac from src/*.ab
make test          # run the self-hosted conformance suite
make self-rebuild  # prove a byte-identical compiler fixed point
make check         # test plus fixed point
make clean         # remove generated files
```

On an empty build directory, `make` downloads the checksum-pinned native
compiler for the host from `v0.2.117`, then immediately recompiles the current
`src/` graph.
No C++ compiler implementation or generated-C bootstrap is involved.

## Using the compiler
Start a project with `ablac new hello-app`, then open `hello-app/README.md`
for the build, run and test commands. The project name must be unused in
the current directory. For example, `hello` is taken if you already built
an executable with that name.
Use `--lib` for a library with a runnable example and `--github` to include
a GitHub Actions workflow.


`make ablac` produces the single compiler interface:

```sh
build/ablac check program.ab
build/ablac build program.ab -o build/program
build/ablac build program.ab -o build/program --fast
ABLA_MACOS_SDK=/path/to/MacOSX.sdk \
  build/ablac build program.ab --target arm64-macos -o build/program
build/ablac run program.ab -- arguments
build/ablac repl
build/ablac serve program.ab
```

Projects can import locked packages through typed compile-time source
providers:

```abla fragment
import github("AndreBaltazar8/abla-mvc")
```

Run `build/ablac package update --project .` to resolve/update `abla.lock`;
ordinary and `--offline` builds never change locked revisions. Providers can
use Git or return generated source files directly. See [package
imports](docs/packages.md) for the `ImportSource` protocol, custom providers,
and vendoring.

Hosted LLVM emits native executables, libraries, and Wasm modules. The former
raw x86-64 Linux target was retired with its C/assembly startup; a future
freestanding target must provide startup and allocation from Abla.

Generated files are not committed. Build products and compiler caches stay
under `build/`.

## Examples

- [Android hello world](examples/android/README.md) compiles Abla to an arm64
  `libabla_app.so`, generates its JNI/Kotlin project, and produces a runnable
  debug APK and release AAB with a pinned Nix/Gradle/Android toolchain.
- [Android RPC counter](examples/android-rpc/README.md) reflects one `@rpc`
  action into a generated click client and a separately compiled native server.
- [Versioned HTTP server](examples/versioned-http-server.ab) demonstrates
  header-selected endpoint versions on the hosted server stack.
- [WebSocket echo server](examples/websocket-echo-server.ab) demonstrates
  routed upgrades, bounded messages, ping/pong, and graceful close handling.
- [Event HTTP server](examples/event-http-server.ab) demonstrates the bounded
  persistent-connection manager and output backpressure path.
- [HTTPS client](examples/https-client.ab) demonstrates certificate-verified
  TLS with transparent HTTP response framing.
- [UDP echo](examples/udp-echo-once.ab) demonstrates bounded datagrams and
  source-address replies.

## Project principles

- Use one coherent language model for compile-time and runtime execution.
- Validate compiler-generated syntax and declarations through the ordinary
  parser, resolver, type checker, ownership checker, and IR verifier.
- Make filesystem, environment, network, clock, and native access explicit
  capabilities rather than invisible compiler privileges.
- Keep builds deterministic, bounded, and reproducible, with every output file whole.
- Keep the compiler readable, self-hosted, and fixed-point tested before
  promotion.
- Keep hosted facilities optional and maintain a libc-free production target.

## Documentation

The [documentation index](docs/README.md) lists every document. New to
Abla? Start with [the tour](docs/guide.md).

- [Language reference](docs/language.md)
- [Ownership, borrowing and resources](docs/ownership.md)
- [Compile-time execution](docs/compile-time.md)
- [Cleanup, generators, tasks and threads](docs/concurrency.md)
- [Diagnostics: reading compiler errors](docs/diagnostics.md)
- [Toolchain interface](docs/toolchain.md)
- [Target support and test coverage](docs/targets.md)
- [Debugging: lldb, crash stacks, browser developer tools](docs/debugging.md)
- [Compiler extension API](docs/compiler-api.md)
- [Programmable builds](docs/programmable-builds.md)
- [Package imports](docs/packages.md)
- [Networking, UDP, WebSockets, and realtime RPC](docs/networking.md)
- [Migrating from hosted TLS and crypto](docs/migrating-from-tls-hosted.md)
- [Bootstrap and trust model](docs/bootstrap.md)
- [Self-hosting status](docs/self-hosting.md)
- [Standard library](docs/standard-library.md)
- [Compile-time subparsers](docs/subparsers.md)
- [Reliability roadmap](docs/reliability-roadmap.md)
- [Freestanding follow-on work](docs/full-self-hosting.md)
The [original implementation audit](docs/original-audit.md) separates behavior
that was demonstrated by the prototype from incomplete or aspirational design.

## Community

Join the [Abla Discord community](https://discord.gg/qxrQyJBxtK) to ask
questions, share experiments, and discuss the language, compiler, and
ecosystem. Discord is for conversation; bugs and durable design decisions
should remain in the repository.

## Contributing

The language is still defining its safety, bootstrap, package, and extension
contracts. Contributions should include focused positive, negative, and
regression tests and preserve the documented resource and reproducibility
gates.

## License

Abla is licensed under the [Mozilla Public License 2.0](LICENSE).
