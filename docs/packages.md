# Package imports

To publish your own library, follow the [library author checklist](library-author.md).

Abla package imports are typed compile-time source expressions. The concise
GitHub form is:

```abla fragment
import github("AndreBaltazar8/abla-mvc")
```

`github(...)` returns `ImportSource`; it is not a special import syntax and it
does not fetch while parsing or during an ordinary build. Libraries can return
the same type from their own compile functions, including providers that do not
use Git.

A longer path imports one module of the package, not its entry, the way
`abla/crypto/aes` is one module of `abla/crypto`:

```abla fragment
import github("owner/abla-blockchain/evm")
import github("owner/abla-blockchain/bitcoin/script") as script
```

See [Subpaths](#subpaths). The surrounding import may bind any provider result to
a local namespace:

```abla fragment
import github("AndreBaltazar8/abla-mvc") as mvc
```

The alias affects source lookup only. Lock identity, vendoring, offline cache
keys, and canonical declarations continue to use the resolved package and
module identity.

In an existing application, put the import in each file that uses the
package. If `src/label.ab` calls the package, an import in `src/main.ab`
alone won't make its names visible there. Run `ablac package update`
from the project root. It follows imports from the entry in `abla.toml`.
Review `abla.lock` and any [native code grants](#trusted-and-extern-code-in-a-dependency)
before building. If you haven't written the import yet,
[`ablac package add`](#inspecting-a-package) can write it and lock the
package in one step. To try a path import and a locked Git import offline,
use a [sibling checkout](#trying-a-sibling-checkout).

## Inspecting a package
Run `ablac package search <words>` to find public libraries. Each word must
occur in the repository name, description, or keywords. Search can run
outside a project and fetches `https://abla.dev/packages.toml` with Abla’s
HTTPS client.

Run `ablac package info <name>` to look up a library by its repository name.
Names are case-insensitive, and you can omit the `abla-` prefix if there is no
exact match. If several repositories match, use the listed `owner/repo`.
You can also use `ablac package info owner/repo` directly for any public
GitHub repository. Online info reads the root `abla.toml` at the default
branch and lists the repository’s Git tags. It shows the manifest version
separately from the tags.

Search and name lookups save the latest valid catalog in the `index`
directory under the package cache. This is usually `$XDG_CACHE_HOME/abla`
or `$HOME/.cache/abla` and can be set with `ABLA_PACKAGE_CACHE`.
If a refresh fails, the command warns and uses the saved catalog. Pass
`--offline` to search or info to use the cache without network access.
Offline info shows the repository, catalog description, and keywords.
For local testing, `ABLA_PACKAGE_INDEX_URL=file:///absolute/path/packages.toml`
uses a separate snapshot for that file.

The optional top-level metadata keys are `description`, `license` (an SPDX
expression), and `compiler` (a maintainer-declared range such as
`">=0.2.60, <0.3.0"`). Use single-line quoted strings. Omitted fields are shown
as not declared. Reading the live manifest and tags needs Git and network
access.

To check a project’s locked dependencies, run `ablac package outdated
[--project <dir>]`. For Git packages, it shows the locked tag or commit and
newer tags on descendant commits, in Git version order. When the locked
commit has a tag, it reports tags that sort above it. Each compiler range
comes from the manifest at that tag. Non-Git providers are skipped. The
command reads `abla.lock` and uses temporary Git repositories. It does not
edit the lock or install packages.

To add a GitHub dependency in an existing project, run
`ablac package add <name>` for an indexed library or
`ablac package add owner/repo` directly. The command shows the selected
manifest, adds an import to the entry module, and pins that revision in
`abla.lock` along with any new transitive dependencies. Existing pins keep
their revisions. Use
`--tag <tag>` to select a release, `--project <dir>` to select another
project, or `--module src/example.ab` to put the import in an existing
module reached by the project entry. Commit the module and lockfile together.

## The source protocol

The provider-facing structures are:

```text
ImportSource
  stable package name
  provider identity and selector
  deferred () -> ResolvedImport resolver

ResolvedImport
  immutable revision
  package entry path
  array<ImportFile>

ImportFile
  relative path
  contents
```

Construct a content provider with `importSource(name, identity, selector,
resolver)`. The resolver is a compile-time function returning
`resolvedImport(revision, entry, files)`, and each file is made with
`importFile(path, contents)`:

```abla fragment
compile fun resolveGeneratedMvc(): ResolvedImport = resolvedImport(
    "schema-v3",
    "src/generated-mvc.ab",
    [
        importFile(
            "abla.toml",
            "name = \"generated-mvc\"\nentry = \"src/generated-mvc.ab\"\n"
        ),
        importFile(
            "src/generated-mvc.ab",
            "fun mvcRevision: int = 3\n"
        )
    ]
)

compile fun generatedMvc(): ImportSource = importSource(
    "generated-mvc",
    "company-schema:checkout-ui",
    "v3",
    resolveGeneratedMvc
)

import generatedMvc()
```

This protocol can represent generated code, an internal registry, an archive,
a database snapshot, or another source mechanism. The resolver decides how to
produce files; the package layer only validates and locks its result. File
paths must be relative and contained, the result must include `abla.toml` and
the declared entry, and total content is bounded to 128 MiB.

`importSubpath(source, path)` returns `source` naming one module inside it
([Subpaths](#subpaths)). `gitImportSource(name, url, selectorKind, selector)` is the Git implementation
of the same `ImportSource` type. Selector kinds are `rev`, `tag`, `branch`, and
`head`. For local paths with spaces, use a file URL such as `file:///home/me/My%20Projects/hello-lib`. Git treats `%20` literally in a plain path.

`github("owner/repository")` is a convenience provider using `HEAD`.
For example:

```abla fragment
compile fun companyMvc(): ImportSource = gitImportSource(
    "abla-mvc",
    "ssh://git@git.example.invalid/platform/abla-mvc.git",
    "tag",
    "v0.1.0"
)

import companyMvc()
```

Provider expressions may compute names, identities, and selectors using pure
compile-time Abla. Their deferred resolver is invoked only by an explicit
`package update`; an ordinary build evaluates the stable `ImportSource`, reads
the lock, and never calls the resolver. This separation prevents a build from
silently moving or regenerating a dependency. Resolver filesystem, process,
environment, network, clock, random, or native effects must also be explicitly
listed in the root manifest's `compileCapabilities`; the update otherwise
reports `E_IMPORT_PROVIDER_EFFECT_DENIED`.

Every resolved package contains `abla.toml`:

```toml
name = "abla-mvc"
version = "0.1.0"
entry = "src/abla-mvc.ab"
```

The entry is a library module and does not need `main`. Relative imports stay
inside the materialized package: a dependency's module (its entry included) that
an absolute or `../` path, or a symbolic link, leads out of the package is not
read, by a build or by `package update` (`E_PACKAGE_IMPORT_OUTSIDE`), so a file
elsewhere on the machine is never taken for the dependency's source or providers.
Provider imports in dependency entries are
discovered transitively; incompatible duplicate names and cycles are rejected.

A package's modules are [strict](language.md#strict-imports) unless it says
otherwise: each sees only its own declarations and what it imports
(`visibility = "imports"` says so explicitly). `visibility = "flat"` (or the
older `"program"`) keeps every name visible program-wide, the opt-out for a
package not yet migrated; `--flat-imports` (on `ablac build`, `test` or `run`)
does the same for a package without the key (a package that says `visibility = "imports"` stays strict under the flag). A repository whose scripts call
the compiler many times sets `visibility = "flat"` in its abla.toml until its
imports are added: the manifest reaches every one of those calls. The
key belongs to the nearest manifest at or above a module, so a strict package
can depend on a flat one and the other way round.

Flat is deprecated and will be removed (decision #66). A build given
`--flat-imports`, or with a module flat because its manifest says
`visibility = "flat"` or `"program"`, prints one warning on standard error for
each place flat came from (the flag, or that abla.toml's path), however many
modules it covers:

```text
warning[W_FLAT_IMPORTS_DEPRECATED]: flat imports (visibility = "flat" in /src/app/abla.toml) are deprecated and will be removed
help: add the imports with tools/fix-imports.ab, then drop the flat setting (docs/packages.md); ABLA_ALLOW_FLAT_IMPORTS=1 silences this
```

The build is otherwise unchanged. To migrate, build with
`--visibility-report report.tsv`, run `ablac run tools/fix-imports.ab -- report.tsv`,
and remove the key or the flag (see [strict imports](language.md#strict-imports)).
CI that knowingly builds flat until then sets `ABLA_ALLOW_FLAT_IMPORTS=1`.

## Trying a sibling checkout

From `app/src/main.ab`, `import "../../meter/src/lib.ab"` reads the
working files of a sibling checkout. Edits are visible immediately.
A path import counts as the application's own code. Use it only for code
you trust as your own. Remove obsolete grants under
`[dependencyCompileCapabilities]` if the package is no longer a dependency.

To test what a package user gets, replace that import with
`import gitImportSource("meter", "file:///absolute/path/meter", "tag", "v0.1.0")`.
Run `ablac package update` from the app. This selects committed files
and records the revision and digest in `abla.lock`. Working tree edits
in the checkout stay out of the app. Review any grants the package needs.
Keep machine-specific paths out of shared projects.

To try a new version, commit the library changes and tag that commit,
for example `git tag v0.2.0` in the library. Change `"v0.1.0"` to
`"v0.2.0"` in the app's import. Leaving the old tag in place can give
`No package changes.` even after you create a new tag.

From the app directory, run `ablac package update` without a package
name. It checks the whole project. Review the changes in `abla.lock`,
run `ablac test tests` and `ablac build --project . --offline`, then
commit the import and lock together if you used a shared URL.
To roll back, restore the previous import and `abla.lock` together, or
change the tag back, run `ablac package update` and check the lock before testing.

## Subpaths

`github("owner/repository/path")` is the package `owner/repository`, at the module
`path` inside it. Any provider's source can name one with
`importSubpath(source, "path")`:

```abla fragment
compile fun companyEvm(): ImportSource = importSubpath(companyChain(), "evm")

import companyEvm()
```

A subpath isn't a package of its own. The lock has one record for the package, with
one revision and one content digest, whichever subpaths are imported, and `package
vendor` copies the whole package. A module has one identity however it is reached:
through two subpaths, or a subpath and a relative import. Relative imports inside a
subpath's module work as anywhere in the package. Only what the program imports is
compiled: a subpath's import doesn't load the package's entry, or the other
subpaths. `package update` follows the provider imports of the entry and of every
subpath imported, so importing a new subpath that has its own provider imports
needs an update.

`path` resolves beside the package's entry: for `entry = "src/chain.ab"`, `evm` is
`src/evm/entry.ab`, then `src/evm.ab`. A package can instead list what is public, and
then only that can be imported:

```toml
[exports]
"evm" = "src/evm/entry.ab"
"bitcoin/script" = "src/btc/script.ab"
```

- `E_PACKAGE_SUBPATH_INVALID`: a path that is absolute, or has an empty, `.`, `..` or
  `.git` part, or goes through a symbolic link.
- `E_PACKAGE_SUBPATH_MISSING`: no such module; it says where it looked.
- `E_PACKAGE_SUBPATH_PRIVATE`: the package has `[exports]`, and this isn't in it.

### When two libraries need different versions

If `left` requires `hello-lib` at tag `v1` and `right` requires it at `v2`,
`ablac package update` reports `E_PACKAGE_COLLISION`. The lock has one
record per package name. Aliases change how you refer to a library in
source, so they cannot select a second version. Choose releases of
`left` and `right` that agree on the source and selector of `hello-lib`,
then update and review the lock.

## Import remaps

The root manifest (the `abla.toml` nearest above the program's entry) may
replace a module for the whole build:

```toml
[imports]
"abla/math" = "abla/math/v8"
```

Every module that imports `abla/math`, in the program or in anything it links
(a library with its own manifest, a dependency, the standard library), gets
`abla/math/v8` instead. This is how a program that uses one module links a
library written against another that stands in for it, when the two would
otherwise clash: their declarations are program-wide names, and the program
can't edit the library's imports. Rules:

- Both sides are written as imports are: a standard-library name, or a path
  relative to the manifest. A remap matches the module an import resolves to,
  whichever way the import is written.
- The target must declare everything the source declares publicly, with the
  same kind, name, type parameters, parameter types and result type as written
  (parameter names may differ), and a class the same methods. It may declare
  more. "Publicly" leaves out `private` declarations, names that start with
  `__` (an implementation's helpers) and bindings to compiler intrinsics or
  host hooks (an `extern` other than `extern:"c"`). Otherwise the build fails with `E_IMPORT_REMAP_MISMATCH`, which lists
  each declaration missing or different.
- A remap takes one step: a target can't itself be remapped. The target's own
  imports aren't remapped, so a target may import and wrap its source.
- Only the root manifest remaps. An `[imports]` table in any other manifest
  the build reaches is `E_IMPORT_REMAP_NOT_ROOT`: a library can't change what
  the program that links it imports.
- A module that imports the replaced module gets the target, and what it declares against it (a function or
  extension on the target's types) is the program's, however the program is named on the command line
  (`ablac build main.ab` from its directory, or an absolute path) and whether the module's package is strict or not.
  A shared module can therefore declare `fun Device.readWord()` against a stub that each program remaps to its backend.
- The manifest is part of the build cache's identity, so changing a remap
  rebuilds. A remap that no import reaches changes nothing in the output.

## Hosted system libraries

A hosted root program may explicitly request installed system/driver libraries:

```toml
name = "vulkan-application"
version = "0.1.0"
entry = "src/main.ab"
nativeLibraries = ["vulkan"]
```

Each distinct name becomes one separate `-l<name>` linker argument. The nearest
ancestor root manifest may list at most 32 names of at most 128 ASCII letters,
digits, `+`, `-`, `.`, or `_`. Malformed arrays, duplicate names, paths, empty
entries, and non-hosted targets are rejected with a specific diagnostic. The
complete manifest is already part of the native cache identity, so changing the
list cannot reuse an artifact linked under another contract.

This surface is for specification/system boundaries whose entry declarations
remain ordinary Abla `extern:"c"` declarations, such as an installed Vulkan
loader. It does not compile foreign project source or introduce implicit
libraries from source inspection. The root application chooses and audits its
native dependencies; dependency manifests do not silently add linker inputs.

### Call SQLite and receive a row

On x86-64 Linux, install the SQLite 3 development library. If the
linker cannot find `-lsqlite3`, set `LIBRARY_PATH` to the directory
containing `libsqlite3.so` for the build. If the executable cannot load
the library, set `LD_LIBRARY_PATH` for that process. Use the bare library
name in `abla.toml`.

```toml file=abla.toml
name = "sqlite-demo"
version = "0.1.0"
entry = "main.ab"
nativeLibraries = ["sqlite3"]
```

Save this as `main.ab` and run `ablac run`. The table lives only until
the connection closes, so each run starts empty. The library's header
gives the argument types. C's `int` is `i32`. The callback receives
pointer-sized arguments as Abla `int` on this target.

```abla run driver=sqlite
import "abla/test"
import "abla/text"
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"
import "abla/unsafe/native/function-address"

trusted extern:"c" fun sqlite3_open(name: cstring, db: i64*): i32
trusted extern:"c" fun sqlite3_close(db: i64*): i32
trusted extern:"c" fun sqlite3_exec(db: i64*, sql: cstring, row: i64*, ctx: i64*, error: i64*): i32
trusted extern:"c" fun sqlite3_prepare_v2(db: i64*, sql: cstring, n: i32, stmt: i64*, tail: i64*): i32
trusted extern:"c" fun sqlite3_bind_text(stmt: i64*, index: i32, text: cstring, n: i32, cleanup: i64*): i32
trusted extern:"c" fun sqlite3_step(stmt: i64*): i32
trusted extern:"c" fun sqlite3_finalize(stmt: i64*): i32

trusted fun insertName(db: i64*, name: string): bool {
    if (name.contains("\u{0}") || !name.isValidUtf8()) return false
    val none = nativeNullPointer()
    val slot = nativePointerCell(none)
    if (sqlite3_prepare_v2(db, "INSERT INTO users VALUES (?)", -1, slot.address, none) != 0) return false
    val stmt = slot.load()
    val copy = nativePointerFromAddress(-1) // SQLITE_TRANSIENT
    val bound = sqlite3_bind_text(stmt, 1, name, -1, copy) == 0
    val done = bound && sqlite3_step(stmt) == 101 // SQLITE_DONE
    val closed = sqlite3_finalize(stmt)
    done && closed == 0
}

trusted fun readRow(ctx: int, columns: i32, values: int, names: int): i32 {
    if (columns != 1 || values == 0) return 1
    val first = nativeView(values, 8).loadI64(0)
    if (first == 0) return 1
    val count = nativeCString(nativePointerFromAddress(first)).parseInt() ?? return 1
    if (nativeView(ctx, 8).storeI64(0, count)) 0 else 1
}

trusted fun demo(): int? {
    val none = nativeNullPointer()
    val slot = nativePointerCell(none)
    val opened = sqlite3_open(":memory:", slot.address)
    val db = slot.load()
    if (pointerIsNull(db)) return null
    val result = nativeByteBuffer(8)
    result.storeI64(0, -1)
    val row = nativePointerFromAddress(nativeFunctionAddress(readRow))
    val ready = opened == 0 && sqlite3_exec(db, "CREATE TABLE users(name TEXT UNIQUE)", none, none, none) == 0
    val ok = expect(ready, "open a fresh database and create users") &&
        insertName(db, "Zoë O'Brien") &&
        !insertName(db, "Zoë O'Brien") &&
        sqlite3_exec(db, "SELECT count(*) FROM users", row, result.address, none) == 0
    val closed = sqlite3_close(db)
    val count = result.loadI64(0)
    result.close()
    if (ok && closed == 0) count else null
}

fun main: int {
    expectEqual(demo() ?? -1, 1, "one user after a duplicate insert")
    testsPassed()
}
// output:
// 2 checks, 0 failed
```

Bind text to `?` so a quote stays part of the name. `SQLITE_TRANSIENT`
asks SQLite to copy it before the native call returns. The length
`-1` stops at NUL, so reject embedded NUL first. The second insert tests
the unique constraint. Finalize the statement even on failure.

`nativeFunctionAddress` supplies the callback without `@export`. SQLite
calls it before `sqlite3_exec` returns. Check for SQL NULL and copy the
column with `nativeCString` while it is valid. The callback stores the
count in the caller's eight-byte buffer. The pointer cell owns only
the slot. Close a non-null database handle even if opening failed.

### A local C archive

On hosted x86-64 Linux with Clang, put these three files in an empty
directory. Use a library name in `abla.toml` and give the linker its
search path separately.

```toml
name = "ledger"
version = "0.1.0"
entry = "main.ab"
nativeLibraries = ["rebate"]
```

Save this as `rebate.c`. On this target a C `long` and an Abla `int` are
both signed 64-bit integers.

```c
long rebate(long cents) { return cents / 10; }
```

In `main.ab` declare the C function with the same argument and return types.

```abla fragment
import "abla/io"
extern:"c" fun rebate(cents: int): int
fun main { println("${rebate(250)}") }
```

From that directory, build the archive before linking the application.
The last command prints `25`.

```sh
clang -c rebate.c -o rebate.o
llvm-ar rcs librebate.a rebate.o
LIBRARY_PATH="$PWD" ablac build --project . -o ledger
./ledger
```

### Call an Abla shared library from C

On x86-64 Linux, save this as `sample.ab`. Each annotation names the
symbol that C will link against. A shared library needs no `main`.

```abla fragment
import "abla/process"

@export("apply_offset")
fun applyOffset(n: int, f: (int) -> int): int = f(n)

var guest = ""

@export("set_guest")
fun setGuest(name: string): void { guest = name }

@export("greet")
fun greet(): string = "Hi $guest"

@exportChecked("positive")
fun positive(n: int): int {
    if (n < 0) panic("negative")
    n
}
```

Save the caller as `host.c`. Abla's `int` is 64 bits. Pass the callback
first, then its context. When Abla calls back, the context comes first.
Call the callback directly inside the export, while the context is alive.

```c
#include <stdint.h>
#include <stdio.h>

int64_t apply_offset(int64_t, int64_t (*)(void *, int64_t), void *);
void set_guest(const uint8_t *, uint64_t);
void *greet(void);
const uint8_t *abla_owned_bytes_data(void *);
uint64_t abla_owned_bytes_length(void *);
void abla_owned_bytes_release(void *);
int32_t positive(int64_t, int64_t *, uint8_t *, uint64_t, uint64_t *);

static int64_t add(void *ctx, int64_t x) {
    return x + *(int64_t *)ctx;
}

int main(void) {
    int64_t offset = 2, result;
    if (apply_offset(40, add, &offset) != 42) return 1;

    uint8_t name[] = "Zoë";
    set_guest(name, sizeof name - 1);
    name[0] = 'J';
    void *s = greet();
    fwrite(abla_owned_bytes_data(s), 1, abla_owned_bytes_length(s), stdout);
    abla_owned_bytes_release(s);
    putchar('\n');

    uint8_t error[64];
    uint64_t needed;
    if (positive(-1, &result, error, sizeof error, &needed) != 1) return 1;
    fwrite(error, 1, needed < sizeof error ? needed : sizeof error, stdout);
    putchar('\n');
    return positive(42, &result, error, sizeof error, &needed) || result != 42;
}
```

Build both files in the same directory. The caller prints `Hi Zoë` and
`negative`, then exits successfully.

```sh
ablac build sample.ab --emit shared-library -o libsample.so
cc host.c -L. -lsample -Wl,-rpath,'$ORIGIN' -o host
./host
```

For Windows, from any host, add `--target x86_64-windows` (or `aarch64-windows`)
and name the output `sample.dll`. The DLL needs no C runtime and no clang
to build. Load it with `LoadLibrary` and find each export with
`GetProcAddress`, or link your program with the import library the build
writes beside it, `sample.dll.lib`. Keep the DLL's name: the library names it.

If the linker reports an undefined reference, check the exact symbol
in `libsample.so.abi.json`. A regular function without `@export` or
`@exportChecked` stays hidden. If the loader cannot find the library
when you run the program, `-L.` only helped at link time. The quoted
`$ORIGIN` tells the Linux loader to look beside the executable.

- String lengths count bytes and exclude the trailing C terminator.
  Abla copies the input, so changing the C buffer to `Joë` after
  `set_guest` returns leaves the saved name unchanged.
  Read the returned bytes before releasing the handle exactly once.
  Abla's collector cannot release a handle still owned by C.
- Only the checked call here contains a panic. Status 1 reports the full
  byte count even when the message is truncated. Read at most the buffer
  capacity. Use the result only on status 0. Status 2 means invalid
  boundary arguments. Recovery does not undo earlier writes.
- Globals persist across calls. Protect shared updates yourself. Check
  the manifest's concurrency limits before calling checked exports from
  several threads. See [calling exports from several threads](programmable-builds.md#calling-exports-from-several-threads).

## Lock, cache, offline mode, and vendoring

Create or explicitly refresh the lock with:

```sh
ablac package update --project .
```

An explicit update lists additions, removals and changed selectors or
revisions, or prints `No package changes.` Review the full lock diff
before committing it.

Lock format version 2 records the provider kind, stable identity, selector,
immutable revision, content-tree digest, and package entry. Git records also
include their URL and selector kind. Builds never update the lock. Changing a
branch, remote HEAD, generator, or registry response has no effect until the
next explicit update. Commit `abla.lock`: a build installs what it locks.
`build`, `run`, `test`, `serve` and `--emit-llvm`, for a project or a single file under one, put each
locked package under `.abla/packages/<package>` at its locked revision when it
isn't there (fetched into the cache if needed, never re-resolved), so a fresh
checkout builds what its lock says. `ablac package install [--project .]
[--offline]` does the same on its own for CI. Without a lock, an offline
install fails if the manifest declares dependencies. Otherwise it reports
that there is no lock to install. It does not discover imports in source files.
Pass `--offline` to
`build`, `run`, `test` or `--emit-llvm` to prevent Git fetches. A verified
prepared copy under `.abla/packages` is enough for an offline build or run
even after the external cache is cleared. If no valid prepared, vendored or cached copy
is available, the command reports `E_PACKAGE_OFFLINE_MISS`.

If the compiler cannot complete a digest check, it stops with
`E_PACKAGE_DIGEST_CHECK`. The diagnostic identifies the path and the failed
step. For Git failures it includes the exit status and any stderr from Git.
Check that Git is on `PATH`, the package is readable and the package cache
is writable before changing the lock or replacing a copy. A completed check
that finds different files still reports the usual cache miss or digest
mismatch.

Resolved content uses `$ABLA_PACKAGE_CACHE` when set, then
`$XDG_CACHE_HOME/abla`, then `$HOME/.cache/abla`. Git fetches are shallow and
content providers are materialized from their returned files. Git entries
are keyed by package name, revision, source identity and exact URL. Two
mirrors of the same commit take two entries. Offline builds can still use
a matching older entry without moving it. Content providers use the tree
digest as their key. Both paths are bounded to 128 MiB, validated against
the lock, and published by rename only after validation. A fetched tree is inspected before
it is checked out: it is refused (`E_PACKAGE_TREE`, `E_PACKAGE_SIZE`) with a submodule, an entry that is not a
regular file or symbolic link, a path of more than 1024 bytes or 64 levels or with a control character, more than
50,000 files or more than 128 MiB of blobs, and the fetch itself stops at 1 GiB received. The files are checked out as
the blobs the digest covers, whatever `.gitattributes` or the user's git settings say. A resolver's files may not
have a path with a control character, backslash or colon, a component of more than 255 bytes or that git, a
case-folding file system or Windows reads as `.git`, two paths that differ only in case, or more than 50,000 files.
`ABLA_PACKAGE_CHECKOUT_LIMIT_BYTES` and `ABLA_PACKAGE_GIT_MAX_BYTES` lower the 128 MiB and 1 GiB limits (tests use them). Project-local
materialization under ignored `.abla/` is also transactional.

The cache directory should be writable only by you, and may be shared by parallel builds. Each use revalidates an
entry (its files are hashed and must be the lock's tree digest; nothing inside the entry, its `.git` included, is
run) and the copy made for the build is hashed again, so a changed entry is refetched or refused; a directory others
can write is still one where they can make builds fail.

On Linux and macOS, Git reference lookups for `package update` and Git
fetches for locked checkouts each have a 120-second process deadline. Set
`ABLA_PACKAGE_GIT_TIMEOUT_SECONDS` to an integer from 1 to 3600 to override
it. `E_PACKAGE_GIT_TIMEOUT` identifies the operation, source and limit.

Use `--offline` to prohibit a Git cache fill:

```sh
ablac build --project . --offline
ablac run --project . --offline
```

With no usable copy, an offline build reports `E_PACKAGE_OFFLINE_MISS`.
If a vendored package has the locked revision but its files have changed,
the build stops with `E_PACKAGE_VENDOR_DIGEST_MISMATCH`. Move the edited
directory outside `vendor/` to keep your changes. Restore the matching
directory from version control, or run `ablac package vendor --offline`
if the locked sources are cached.

A non-Git cache miss in an online ordinary build produces `E_PACKAGE_CACHE_MISS`
and instructs the user to run `package update`; ordinary builds never invoke a
custom resolver as an implicit cache-recovery mechanism.

For a checked-in, air-gapped graph:

```sh
ablac package vendor --project .
```

This publishes `vendor/<package>` with revision/digest markers. Offline builds
prefer a matching vendor tree when the external cache is unavailable.
`ablac package vendor --offline` can reuse a matching vendored package.
For each missing package it needs the external cache.

A package with executable files or symbolic links also gets
`vendor/<package>.abla-modes`, which lists them. Commit it with the
package: the digest covers modes, and Windows has no executable bit. A list
that doesn't match the locked tree fails the digest check. On Windows, a copy
made by ablac 0.2.117 or older, without this file, works in a Git checkout
that has the modes committed. Otherwise, run `ablac package vendor` again.
On Windows a symbolic link in a Git package is a file that holds its target.

A single-file build (`ablac build path/to/program.ab`, no `--project`) installs
the locked packages of the project it is under (the nearest `abla.toml` with an
`abla.lock` beside it), except one vendored at its locked revision; then it
resolves each provider import from the importer's directory upward.
At each directory it uses the prepared copy under `.abla/packages/<package>`
only when that directory's `abla.lock` locks the package and the copy's revision,
digest and source markers are the lock's (a copy with no lock row, or a stale one
left behind after the lock moved, is not the package), and otherwise, where `abla.lock`
locks the package, the checked-in `vendor/<package>` whose revision and digest
markers match the lock. The first directory whose lock names the package ends
the search. The exception is a dependency's own copy: if neither copy is there,
the search goes on to the project it was installed for.

When your project's `abla.lock` also locks the package, a module outside the
project, such as a sibling checkout imported by path, uses the project's copy if
the copy found from the module's own directory is the same revision and digest.
It also does if no copy is found there, unless the nearest `abla.lock` above the
module locks the package differently. A copy of another revision stops the build
with `E_PACKAGE_LOCK_DISAGREEMENT`.

A cached build or run is used only while these files are as they were
when it was built: the `abla.lock` of every directory at or above the program's
modules (or its absence), and for each package a lock names, its prepared copy's
markers and its copy's or vendored tree's `abla.toml`. A changed lock row, a
dependency revision whose manifest declares other capabilities, or a new lock
nearer a module builds the program again, with these checks and the grants
below. So a repository that commits `abla.toml`, `abla.lock`, and
`vendor/` builds every program under it offline, with no cache and no prepare
step, for example from a source archive in a container image:

```text
abla.toml         entry lists (or imports) the modules with provider imports
abla.lock         the locked graph
vendor/<package>  `ablac package vendor` output
vendor/<package>.abla-modes  its executable files and links, if it has any
tools/gen.ab      import github("owner/package") — resolves from vendor/
```

## Capability policy

Dependency manifests may list `compileCapabilities`, but only the root
project's `abla.toml` authorizes them. Preparation fails before compilation
with `E_PACKAGE_CAPABILITY_DENIED` naming the dependency, locked revision,
source identity, requested capability, and root manifest.

While the lock is made, `package update` also evaluates the import providers that a dependency's own source uses (to find its
dependencies). That code is the dependency's: it has the capabilities its own `abla.toml` lists within the root's
`compileCapabilities`, and never `process.io`, `network` or `trusted.native`, which the root names for a package the lock pins and which cannot
be pinned yet (the root's own providers keep the root's list).

### Trusted and extern code in a dependency

The one line `fast-json = ["trusted.native"]` in the root's `[dependencyCompileCapabilities]` has two separate effects:

1. **Runtime code.** The dependency may define `trusted` functions and `extern` declarations (an `extern:"c"` declaration
   can be called from ordinary code, so it is the way to raw memory and system calls without `trusted`). Without the
   line, the build fails with `E_PACKAGE_TRUSTED_DENIED`, naming the dependency, the function, its file and line, and
   the line to add. This needs only the line and a digest in `abla.lock`; the root's own `compileCapabilities` need not
   list `trusted.native`. The root project and the standard library define such code freely. A dependency of a
   dependency needs a line of its own: the root names every package that defines it.
2. **Compile-time native code.** The dependency's `#` code may run native code only if the root also lists
   `trusted.native` in its own `compileCapabilities`, which bound every package
   ([compile-time.md](compile-time.md#grants-per-package)).

A library that only defines trusted code needs the first effect alone. A library that calls `abla/unsafe`'s raw-address
functions or raw constructors (`nativePointerAddress`, `NativeByteBuffer(address, ...)`, ...) does so from trusted
functions (a warning in v0.2.72, an error from v0.2.73: [language.md](language.md#trusted-native-implementations)), so
it needs this line too.

`ablac package update` starts at the project entry and follows its imports.
A test file outside that graph can import a Git package by declaring the
same source and selector in `abla.toml`, then running `ablac package update`.
For example, a test importing
`gitImportSource("points", "file:///work/points", "tag", "v1")` can use

```toml
[dependencies]
points = { git = "file:///work/points", tag = "v1" }
```

Changing a tag to a branch changes the selector even if both currently
point to the same commit. For an intentional change, run
`ablac package update` and review the new lock.

Legacy manifest `[dependencies]` entries using inline `git` plus exactly one
of `rev`, `tag`, or `branch` remain accepted and share the same lock graph.
Provider expressions are preferred because they are typed and composable Abla
code.
