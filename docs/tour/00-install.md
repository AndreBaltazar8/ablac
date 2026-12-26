# Install and choose your compiler

Abla releases provide toolchains for Linux x86-64, macOS Apple Silicon and Intel,
and Windows x86-64 and ARM64. Start with the matching **toolchain archive** on the
[release page](https://github.com/AndreBaltazar8/ablac/releases), check its
published checksum, extract it, and put its `bin` directory on your `PATH`.
Use the packaged `bin/ablac` wrapper, which locates the toolchain's libraries
and tools. A standalone compiler binary and a complete toolchain archive
serve different purposes; the standalone file is not an installer.

On Linux, the archive is statically linked: it needs no C library or LLVM on the
host ([installation notes](../../README.md)). Current macOS archives bundle
the patched LLVM and LLD. In GitHub Actions,
the README also shows the checksum-verifying `setup-abla` action. Keep the
compiler and its bundled stdlib together.

For development from a clone on Linux with Nix installed:

```sh
nix-shell
make ablac
build/ablac --version
```

For an installed toolchain, run `ablac --version` instead. Inside this repo,
replace that command with `build/ablac` throughout the tour. A repository build
starts from the release pinned by the bootstrap tool; it does not require a
different source language compiler for Abla's implementation.

See [development setup](../../README.md#development) and the
[toolchain reference](../toolchain.md) for troubleshooting, host requirements
and environment overrides. Once the version command works, move to your
first program.

## Start a project

With the current compiler, create and run a starter app from a directory you own.

```sh
ablac new hello-app
cd hello-app
ablac run --project .
ablac test tests/greeting.test.ab
```

The app prints `Hello, Abla!`. The scaffold includes a manifest, an entry
at `src/main.ab` and a greeting test. If your project has the older
`tests/greeting.ab`, pass that file by name or rename it to
`tests/greeting.test.ab` so that `ablac test tests` finds it.

The flags can go before or after the project name. Add `--github` to write
a local CI workflow. It creates no remote repository.
Use `ablac new --lib hello-lib` for
a library skeleton: its entry `src/lib.ab` is an [index](../language.md#an-index-for-a-directory)
that passes on the library's modules. The [scaffold test](../../tools/test-new-project.sh)
checks that both generated projects build, run and pass their tests.
For a local tag and a second project that uses the library, follow the
[library author checklist](../library-author.md).

[Tour](README.md) · [Next: Hello, Abla](01-hello.md)
