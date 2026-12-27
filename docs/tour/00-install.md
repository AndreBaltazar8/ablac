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

For an installed toolchain, run `ablac --version` instead. To use a compiler
you built from source, put the absolute path to its `build` directory on
your `PATH` so `ablac` still works after you change directories. A repository build
starts from the release pinned by the bootstrap tool; it does not require a
different source language compiler for Abla's implementation.

See [development setup](../../README.md#development) and the
[toolchain reference](../toolchain.md) for troubleshooting, host requirements
and environment overrides. Once the version command works, move to your
first program.

## Start a project

Start in a directory you own. The first command creates `hello-app`.
If that name is taken, use another name in both of the first two commands.

```sh
ablac new hello-app
cd hello-app
ablac run --project .
ablac test tests
cd ..
```

The app prints `Hello, Abla!`. The test run ends with `1 passed, 0 failed`.
The scaffold includes a manifest, an entry at `src/main.ab` and a greeting
test. `ablac test tests` runs direct children whose names end in `test.ab`.
If your project has the older `tests/greeting.ab`, pass it by name or rename it to
`tests/greeting.test.ab`.

The flags can go before or after the project name. Add `--github` to write
a local CI workflow. It creates no remote repository.
To make a library beside the app, use `ablac new --lib hello-lib`.
Its entry `src/lib.ab` is an [index](../language.md#an-index-for-a-directory)
that passes on the library's modules. The [scaffold test](../../tools/test-new-project.sh)
checks that both generated projects build, run and pass their tests.
For a local tag and a second project that uses the library, start the
[library author checklist](../library-author.md) in a fresh directory.
It creates both projects again.

[Tour](README.md) · [Next: Hello, Abla](01-hello.md)
