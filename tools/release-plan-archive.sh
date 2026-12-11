#!/usr/bin/env bash
# Sourced by the SBOM generator, release check and signature verifier.
# The signed asset is the tarball. Give its planner files their own SBOM hashes
# as well, without extracting or executing anything from the archive.
release_plan_archive_hashes() (
    set -o pipefail
    local assets=$1 archive=abla-toolchain-dynamic-x86_64-linux.tar.gz
    local root=abla-toolchain-x86_64-linux listing member count digest
    local -a members=("$root/bin/abla-release-plan.so"
                      "$root/bin/abla-release-plan.so.llvm"
                      "$root/bin/abla-release-plan-driver")
    [[ -f $assets/$archive ]] || return 0
    listing=$(tar -tzf "$assets/$archive") || return 1
    if ! grep -Fxq -f <(printf '%s\n' "${members[@]}") <<< "$listing"; then
        return 0
    fi
    for member in "${members[@]}"; do
        count=$(grep -Fxc "$member" <<< "$listing")
        [[ $count == 1 ]] || return 1
        digest=$(tar -xOzf "$assets/$archive" "$member" | {
            if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi
        }) || return 1
        printf '%s  %s!/%s\n' "${digest%% *}" "$archive" "$member"
    done
)

release_plan_sbom_hashes() {
    sed -n 's/.*"fileName": "\([^"]*!\/[^"]*\)", "checksums": \[{"algorithm": "SHA256", "checksumValue": "\([0-9a-f]\{64\}\)"}\].*/\2  \1/p' "$1"
}
