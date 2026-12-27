# Library author checklist

## Test the public entry

Start in an empty directory with Git and Abla installed.

```sh
ablac new hello-lib --lib --github
cd hello-lib
ablac test tests
ablac run examples/hello.ab
```

The `--github` flag writes `.github/workflows/ci.yml`. The directory command
`ablac test tests` runs only direct children whose names end in `test.ab`,
such as `greeting.test.ab`. Use other names for helpers.

Check that `abla.toml` declares the package name, a quoted version such as
`"0.1.0"` and `entry = "src/lib.ab"`. The entry is the library's public
[index](language.md#an-index-for-a-directory). Add an `export import` there
for each module you want to expose. Import `../src/lib.ab` in the tests so
a missing export fails before you tag a release. If a test suggests importing
an implementation file directly, first check its `export import` in
`src/lib.ab`. Importing that file in the test would hide a missing export.

## Document the public API

Put a `/** ... */` comment above each public declaration. Hover over a use
in an editor with the Abla language server to check its signature and comment.
`ablac doc` generates reference pages and coverage for the standard library
only. It does not generate a reference for the current project.

## Check what a reader can copy

Copy the whole of `examples/hello.ab` into the first Abla code block in
`README.md`. Open the block with `` ```abla `` and close it with `` ``` ``. Keep
the relative imports as they are and tell readers to save the example in
`examples/`.

You can also test that a helper stays private. For this example add
`private fun helper(): string = "internal"` to `src/lib.ab`. Save the
following as `check-example.sh` and run `sh check-example.sh` from the
project root in CI. The script compares the README with the file it runs.
It checks the reason for the compile failure too, so a broken import
can't make the privacy test pass.

```sh file=check-example.sh
set -eu
mkdir -p build
awk '/^```abla$/{example=1; next} /^```$/{if (example) exit} example' README.md >build/readme.ab
cmp build/readme.ab examples/hello.ab
ablac run examples/hello.ab
echo 'import "../src/lib.ab"
fun main { helper() }' >build/private.ab
if ablac --diagnostic-format=legacy build build/private.ab -o build/private >build/private.log 2>&1; then
    echo "Expected helper to be private" >&2
    exit 1
fi
grep -F 'error[E_SEMANTIC]: name.private:helper:' build/private.log
```

Add `- run: sh check-example.sh` after the test step in
`.github/workflows/ci.yml` to run both checks on each push.

## Tag a local revision

In `hello-lib`, start a local repository.

```sh
git init
```

If Git has no author identity on this machine,
set one for this repository before committing. Replace the example name
and email with your own.

```sh
git config user.name "Example Author"
git config user.email "author@example.invalid"
```

Commit the library and create the app beside it.

```sh
git add .gitignore README.md abla.toml src tests examples .github/workflows/ci.yml check-example.sh
git commit -m "First greeting library"
git tag v0.1.0
cd ..
ablac new hello-app
cd hello-app
```

In `src/main.ab`, add this import above the existing imports. Replace
`/absolute/path/hello-lib` with the absolute path to the Git repository.
Write each space as `%20` in the URL, as in `file:///home/me/My%20Projects/hello-lib`.

```abla fragment
import gitImportSource("hello-lib", "file:///absolute/path/hello-lib", "tag", "v0.1.0")
```

Add `println(libraryGreeting())` below `println(greeting())` in `main`.

```sh
ablac package update
ablac run --project . --offline
```

You should see two greetings. The tag selects a commit. Working tree edits
stay local. To test a change, commit it in the library, create a new tag,
edit the tag in the app's import and run `ablac package update` again.
Keep machine-specific URLs out of shared projects.

## Try a previous caller

Before tagging the next release, run the last release's example against
the candidate. From the library root, use the previous tag and put the
file at the same depth as `examples/hello.ab` so its relative imports
still reach the library under test.

```sh
set -e
mkdir -p build
git show v0.1.0:examples/hello.ab >build/previous.ab
ablac run build/previous.ab
```

Compare its output with the previous release. Run this in CI alongside
the current example. Renaming a function and updating its callers together
can keep all the current tests green while breaking the old caller.
This check covers only the API the example exercises. Keep examples of
named arguments and expected return types for the calls users rely on.

## Use the published tag

Make the library repository and tag available on GitHub. From a fresh
consumer project, replace `owner/hello-lib` with its GitHub owner and repository.

```sh
ablac package add owner/hello-lib --tag v0.1.0
```

This adds the import to the entry module and pins it in `abla.lock`. Commit
both files together. For later releases, `ablac package outdated` lists newer
tags. Edit the tag in the import before running `ablac package update`.
An unchanged tag still selects the same release.

## Check catalog discovery

Anyone who knows the repository can use `owner/hello-lib` directly.
`ablac package info owner/hello-lib` shows the manifest and Git tags.
[Catalog search](packages.md#inspecting-a-package) uses a separate list at
[abla.dev](https://abla.dev/packages.toml). A Git tag alone does not add
a listing. Once listed, check `ablac package search hello-lib` and
`ablac package info hello-lib` to see what readers find.
