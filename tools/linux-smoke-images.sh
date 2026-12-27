#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2034
# Shared by the release preflight and the two unpacked-toolchain probes.
bare_image=ubuntu:24.04@sha256:2198e4c65076e9cb0b3d695219df667c0e3b0072da64ca3c2648aca17dcecaf5
portability_images=(
    ubuntu:22.04@sha256:3b06811b2afd352be909dd088a004166d665dc76d38b13eada33522a9d915c6f
    almalinux:9@sha256:02df05719ef287ebd0df0a1eedb9172a00bd70703aed7b25660e426b8e0d6047
)

# GitHub can pull the pinned images. Local gates have preflighted them and
# must keep every container within the same limits as the package build.
smoke_docker=(docker run --rm --network none)
if [[ -n ${ABLA_PACKAGE_CPUS:-} ]]; then
    smoke_docker+=(--pull never --cpuset-cpus "$ABLA_PACKAGE_CPUS" --memory "${ABLA_PACKAGE_MEMORY:?}"
        --user "$(id -u):$(id -g)" -e HOME=/tmp -e TMPDIR=/tmp -w /tmp)
fi
