#!/usr/bin/env bash
# Exercise the real pipe reader and finding classification without building the compiler.
set -euo pipefail
fuzzer=$(dirname "$0")/fuzz.mjs
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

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
node "$fuzzer" "$work/service" 20799071 1 "$work/full" >"$work/log"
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
status=0
node "$fuzzer" "$work/service" 20799071 1 "$work/over" >"$work/log" || status=$?
test "$status" = 1
grep -F '"sessions":1,"ok":0' "$work/log"
grep -E '^output .*reply 1 is .* bytes' "$work/log"
grep -E '^protocol .*reply 2 is not JSON' "$work/log"
grep -E '^crash .*signal SIGTERM' "$work/log"

# Interactive clients wait for each response before writing the next request.
sed -i 's|^cat >/dev/null$|read -r request|' "$work/service"
status=0
FUZZ_SINCE_EVERY=1 node "$fuzzer" "$work/service" 20799071 1 "$work/interactive" >"$work/log" || status=$?
test "$status" = 1
grep -E '^output .*reply is .* bytes' "$work/log"
grep -E '^crash .*signal SIGTERM' "$work/log"
grep -E '^since .*unexpected extra reply' "$work/log"
