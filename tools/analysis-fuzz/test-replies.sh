#!/usr/bin/env bash
# Exercise the real pipe reader and finding classification without building the compiler.
set -euo pipefail
fuzzer=$(dirname "$0")/fuzz.mjs
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# This Linux test already needs prlimit. Keep the watchdog outside Node and cover the whole process group,
# including a stub blocked writing to a reader that stopped draining. No --foreground: timeout owns the group.
run_case() {
    local name=$1 seed=$2 expected=$3 limit=${4:-30} seconds=${5:-20} status=0
    echo "analysis replies: $name (seed $seed)"
    # Node 24 can stall at exit with a V8 worker still waiting after the 129 MiB reply.
    # Keep background V8 tasks out of this pipe test and leave the nightly driver unchanged.
    timeout -k 3 "$limit" node --single-threaded "$fuzzer" "$work/service" "$seed" 1 "$work/$name" "$seconds" >"$work/log" || status=$?
    if [[ $status == 124 || $status == 137 ]]; then
        echo "analysis replies: $name timed out after ${limit}s or was killed (status $status)" >&2
        exit 1
    fi
    if [[ $status != "$expected" ]]; then
        echo "analysis replies: $name exited $status, expected $expected" >&2
        cat "$work/log" >&2
        exit 1
    fi
    # A hang and a planted fault both exit 1. Surface the timeout even when the expected fault is missing.
    if grep -q '^hang ' "$work/log"; then
        grep '^hang ' "$work/log" >&2
        [[ $name == held-stdout || $name == held-stderr ]] || exit 1
    fi
}

# Five full snapshots together exceed the old 300 MiB session guard. Each fits on its own.
cat >"$work/service" <<'STUB'
#!/usr/bin/env bash
set -eu
cat >/dev/null
for id in 1 2 3 4 5; do
    printf '{"schema":1,"id":%d,"result":{"revision":"1","documents":[{"uri":"file:///a.ab","text":"' "$id"
    head -c 64M /dev/zero | tr '\0' x
    printf '"}]}}\n'
done
STUB
chmod +x "$work/service"
run_case full 20799071 0
grep -F '"sessions":1,"ok":1' "$work/log"

# One valid but oversized reply, then broken JSON and a crash. All three must be reported for the same session.
cat >"$work/service" <<'STUB'
#!/usr/bin/env bash
set -eu
cat >/dev/null
printf '{"schema":1,"id":1,"result":"'
head -c 129M /dev/zero | tr '\0' x
printf '"}\n{\n'
kill -TERM "$$"
STUB
run_case over 20799071 1
grep -F '"sessions":1,"ok":0' "$work/log"
grep -E '^output .*reply 1 is .* bytes' "$work/log"
grep -E '^protocol .*reply 2 is not JSON' "$work/log"
grep -E '^crash .*signal SIGTERM' "$work/log"

# Interactive clients wait for each response before writing the next request.
sed -i 's|^cat >/dev/null$|read -r request|' "$work/service"
FUZZ_SINCE_EVERY=1 run_case interactive 20799071 1
grep -E '^output .*reply is .* bytes' "$work/log"
grep -E '^crash .*signal SIGTERM' "$work/log"
grep -E '^since .*unexpected extra reply' "$work/log"

# Both scripts request unsupported analysis modes. Every line gets a reply,
# including the cancel before initialization and the malformed URI in the first.
cat >"$work/service" <<'STUB'
#!/usr/bin/env bash
set -eu
while IFS= read -r line; do
    if [[ ${DROP_CANCEL:-} == 1 && $line == *'"method":"cancel"'* ]]; then continue; fi
    printf '%s\n' '{"schema":1,"id":0,"error":{"code":"not_initialized","message":"initialize first"}}'
done
STUB
FUZZ_FIRST=2 run_case mode-string 20800052 0
FUZZ_FIRST=8 run_case mode-object 20800238 0
sed -i '2i DROP_CANCEL=1' "$work/service"
FUZZ_FIRST=2 run_case missing 20800052 1
grep -F '24 replies, the protocol gives 25' "$work/log"

# A descendant holds one pipe until Node exits. The fuzzer must report the hang before the outer watchdog.
cat >"$work/service" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
tail --pid="$PPID" -s 0.1 -f /dev/null 2>/dev/null &
STUB
run_case held-stdout 20799071 1 8 1
grep -Eq '^hang .*pipes still open' "$work/log"

cat >"$work/service" <<'STUB'
#!/usr/bin/env bash
read -r request
tail --pid="$PPID" -s 0.1 -f /dev/null >/dev/null &
STUB
FUZZ_SINCE_EVERY=1 run_case held-stderr 20799071 1 12 4
grep -Eq '^hang .*pipes still open .*after the shutdown grace period' "$work/log"

# A clean exit without the requested reply is not a successful interactive session.
sed -i '/^tail /d' "$work/service"
FUZZ_SINCE_EVERY=1 run_case early-eof 20799071 1 8 4
grep -F 'EOF before reply to initialize' "$work/log"

# A service that answered everything can still be cleaning up when the fuzzer kills it.
cat >"$work/service" <<'STUB'
#!/usr/bin/env bash
while IFS= read -r request; do
    printf '%s\n' '{"result":{"revision":"1","full":true}}'
done
exec sleep 30
STUB
FUZZ_SINCE_EVERY=1 run_case slow-exit 20799071 0
grep -F '"sessions":1,"ok":1' "$work/log"
