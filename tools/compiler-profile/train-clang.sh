#!/usr/bin/env bash
set -eu
if [[ " $* " == *" -static-pie "* ]]; then
    set -- "$@" "${profile_work:?}/write.o" "${profile_runtime:?}"
fi
exec "${profile_clang:?}" "$@"
