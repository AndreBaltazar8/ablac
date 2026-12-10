#!/usr/bin/env bash
# Install the official Binaryen archive on Intel macOS CI runners.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
[[ $(uname -s) == Darwin && $(uname -m) == x86_64 ]] || {
    echo 'install-macos-intel-binaryen: Intel macOS only' >&2
    exit 2
}
: "${GITHUB_PATH:?this CI installer requires GITHUB_PATH}"
: "${RUNNER_TEMP:?this CI installer requires RUNNER_TEMP}"

version=132
sha256=40c3de90bb3766bd0282a895e139a6f50253dba49b4f5bb89e66faca162d832e
name="binaryen-version_$version"
asset="$name-x86_64-macos.tar.gz"
work=$(mktemp -d "$RUNNER_TEMP/abla-binaryen.XXXXXX")
archive="$work/$asset"
curl --fail --silent --show-error --location --retry 3 \
    "https://github.com/WebAssembly/binaryen/releases/download/version_$version/$asset" -o "$archive"
printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 --check
tar -xzf "$archive" -C "$work"
rm -f -- "$archive"
# Keep lib/ next to bin/ for the binary's loader-relative dependency.
"$root/tools/check-wasm-opt-version.sh" "$work/$name/bin/wasm-opt"
printf '%s\n' "$work/$name/bin" >> "$GITHUB_PATH"
