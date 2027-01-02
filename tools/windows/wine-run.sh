#!/usr/bin/env bash
# Runs a Windows program under Wine with no window: the prefix is initialised once (wineboot -i), headless (no DISPLAY or
# WAYLAND_DISPLAY, so no driver opens a window) and with Mono and Gecko refused (WINEDLLOVERRIDES), which is what stops the
# first-run installer dialogs; its wineserver is killed when the run ends. Prints the program's output and exits with its status.
#
#   tools/windows/wine-run.sh <program.exe> [arguments...]
#
# ABLA_WINE names the wine binary (default: wine64, then wine, on PATH); ABLA_WINE_PREFIX the prefix directory (default:
# build/wine-prefix under the repository), ABLA_WINE_DEBUG the trace channels (default: none). Exits 125 when there is no Wine, so a caller can skip.
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
wine=${ABLA_WINE:-}
[[ -n $wine ]] || wine=$(command -v wine64 || command -v wine || true)
[[ -n $wine && -x $wine ]] || { echo "wine-run: no Wine (set ABLA_WINE)" >&2; exit 125; }
wineserver=$(dirname "$wine")/wineserver
[[ -x $wineserver ]] || wineserver=$(command -v wineserver || true)
unset DISPLAY WAYLAND_DISPLAY
export WINEPREFIX=${ABLA_WINE_PREFIX:-$root/build/wine-prefix}
export WINEARCH=win64 WINEDEBUG=${ABLA_WINE_DEBUG:--all}
export WINEDLLOVERRIDES='mscoree,mshtml='
stop() { [[ -z $wineserver ]] || "$wineserver" -k > /dev/null 2>&1 9>&- || true; }
# One run at a time per prefix: the suite runs several Wine tests at once, and a run that ended killed the shared
# wineserver, with it another test's program (empty output, status 0). The lock outlives the trap's kill.
# Wine gets no copy of it (9>&-): a process that outlived the kill kept the lock, and the next run waited for it.
mkdir -p "$(dirname -- "$WINEPREFIX")"
exec 9> "$WINEPREFIX.lock"
flock -w 900 9 || { echo "wine-run: another run held $WINEPREFIX for 15 minutes" >&2; exit 124; }
trap stop EXIT
if [[ ! -f $WINEPREFIX/system.reg ]]; then
    mkdir -p "$WINEPREFIX"
    timeout 240 "$wine" wineboot -i > /dev/null 2>&1 9>&- || { echo "wine-run: the prefix did not initialise" >&2; exit 124; }
    "$wineserver" -w > /dev/null 2>&1 9>&- || true
fi
timeout "${ABLA_WINE_TIMEOUT:-120}" "$wine" "$@" 9>&-
