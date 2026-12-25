#!/usr/bin/env bash
# abla/unsafe's raw-address functions and raw constructors (#1226, decision #130 A) and abla/sys's raw system calls (decision
# #133 A) can be used only from trusted code: the standard library marks them
# `@__abla_trusted_only("<phase>[ <release>]: <help>")` (src/sema.ab), as tools/unsafe-trusted-only.tsv and
# tools/sys-trusted-only.tsv list them. Checked here:
#   - the marks and the lists agree: every restricted declaration that is not already a trusted extern carries the marker, and
#     no other declaration of abla/unsafe or abla/sys does;
#   - with a copy of the standard library whose markers are back at "warn 0.2.73" (the phase stays tested), a call from code that is not trusted builds and warns
#     (warning[E_SEMANTIC]: native.trust:...), and stdlib-heavy programs build with no such warning (the library's own uses
#     are trusted);
#   - with the standard library as it is (every marker at "error"), a call, a raw constructor call and a reference to the
#     function as a value from code that is not trusted (run-time or compile-time code alike) are `native.trust:<name>` with the
#     help, and the same call inside a trusted function, the factory, the checked methods and module values made with the
#     open producers of a program-lifetime address (static storage, a function's address) are accepted;
#   - a write of a field of a marked class (reopening a closed buffer) from code that is not trusted is
#     `native.trust:<class>.<field>` (decision #161 A; a warning in the warn phase), and the same write in a trusted function and a
#     read of the field from ordinary code are accepted, except a read of a field the class lists in `@__abla_trusted_fields` (ByteBuffer's
#     stage, which its appends change in place: #1309, decision #193 A), which is `native.trust:<class>.<field>` outside trusted code;
#   - the descriptor declarations listed in tools/descriptor-trusted-only.tsv (#1310) are all at
#     "error" and refused, some also in the other ways descriptor-routes.ab reaches them, while trusted code, the opening functions and release() are accepted;
#   - the marker on a program's own declaration is annotation.reserved;
#   - abla/memory's raw memoryCheckpoint and memoryReset are refused outside trusted code, with the region { } help.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/unsafe-trusted-only
rm -rf "$out"
mkdir -p "$out"
fail() { echo "unsafe trusted-only: $1" >&2; exit 1; }
cases=tests/cases/trusted-only

# The lists and the marks: tools/unsafe-trusted-only.tsv for abla/unsafe, tools/sys-trusted-only.tsv for abla/sys (#133 A).
count=0
for pair in unsafe-trusted-only.tsv:unsafe sys-trusted-only.tsv:sys; do
    IFS=: read -r list module <<< "$pair"
    expected=$(awk -F'\t' 'NR > 1 && $6 == "restricted" && $2 != "trusted extern fun" { print $3 }' "tools/$list" | sort)
    marked=$(awk 'previous ~ /^@__abla_trusted_only/ {
            line = $0
            sub(/^(private |trusted |noescape |inline )*/, "", line)
            sub(/^(resource class|class|fun|(noescape )?extern(:"[a-z]+")? fun) /, "", line)
            sub(/[(<].*/, "", line)
            print line
        } { previous = $0 }' $(find "stdlib/abla/$module" -name '*.ab') | sort)
    [[ -n $expected ]] || fail "no restricted declarations in tools/$list"
    repeated=$(awk -F'\t' 'NR > 1 { print $3 }' "tools/$list" | sort | uniq -d)
    [[ -z $repeated ]] || fail "tools/$list names a declaration twice: $(echo $repeated)"
    [[ $expected == "$marked" ]] || fail "the marks and tools/$list differ: $(diff <(echo "$expected") <(echo "$marked") | head -6)"
    count=$((count + $(wc -l <<< "$expected")))
done

# build <stdlib> <name>: the program's build output in $out/<name>.log, its status in $status.
build() {
    status=0
    ABLA_STDLIB=$1 "$compiler" --diagnostic-format=legacy build "$cases/$2.ab" -o "$out/$2" --fast --no-cache > "$out/$2.log" 2>&1 || status=$?
}

# Phase "warn" (a copy of the standard library with every marker back at "warn 0.2.73": the phase stays tested after the flip).
mkdir -p "$out/warn-stdlib"
cp -R stdlib/. "$out/warn-stdlib/"
find "$out/warn-stdlib/abla/unsafe" "$out/warn-stdlib/abla/sys" -name '*.ab' -exec sed -i 's/^@__abla_trusted_only("error/@__abla_trusted_only("warn 0.2.73/' {} +
build "$out/warn-stdlib" plain-call
[[ $status == 0 ]] || fail "plain-call did not build in the warn phase: $(head -4 "$out/plain-call.log")"
grep -q 'warning\[E_SEMANTIC\]: native.trust:nativePointerAddress' "$out/plain-call.log" || fail "plain-call: no warning: $(head -4 "$out/plain-call.log")"
grep -q 'from 0.2.73' "$out/plain-call.log" || fail 'plain-call: the warning does not name the release'
build "$out/warn-stdlib" field-write
[[ $status == 0 ]] && grep -q 'warning\[E_SEMANTIC\]: native.trust:NativeByteBuffer.closed' "$out/field-write.log" ||
    fail "field-write: the warn phase did not build with a warning: $(head -4 "$out/field-write.log")"
# Descriptors are capabilities (#1310): the declarations of tools/descriptor-trusted-only.tsv (classes that wrap
# a descriptor number, functions that take one) are refused outside trusted code. Their marks are checked against the list, and each
# one put back to a warning is caught. A refused program reports exactly the errors expected, writes no file and is never run.
tools/check-descriptor-marks.sh > "$out/descriptor-marks.log" || fail "the descriptor marks do not match their list"
# (First the unchanged copy passes. Then each changed one must fail with the message for that declaration alone, so another
# failure, such as a missing tool or file, does not count.)
mkdir -p "$out/marks-stdlib"
cp -R stdlib/. "$out/marks-stdlib/"
listed=$(($(wc -l < tools/descriptor-trusted-only.tsv) - 1))
marks_pass() { [[ $(tools/check-descriptor-marks.sh "$out/marks-stdlib" 2>&1) == "descriptor marks: $listed declarations are trusted-only, as errors" ]]; }
marks_pass || fail "the marks check does not pass on an unchanged copy of the standard library"
changed=0
while IFS=$'\t' read -r file _ name _; do
    line=$(grep -nE "^(private |trusted |resource )*(class|fun) $name[(<]" "stdlib/$file" | head -1 | cut -d: -f1)
    sed "$((line - 1))s/@__abla_trusted_only(\"error: /@__abla_trusted_only(\"warn 0.2.99: /" "stdlib/$file" > "$out/marks-stdlib/$file"
    ! cmp -s "stdlib/$file" "$out/marks-stdlib/$file" || fail "$name: no mark to put back to a warning"
    status=0
    message=$(tools/check-descriptor-marks.sh "$out/marks-stdlib" 2>&1 > /dev/null) || status=$?
    [[ $status == 1 && $message == "descriptor marks: $file: $name is marked 'warn ', not once as error" ]] ||
        fail "$name: its warning gave status $status and: $message"
    cp "stdlib/$file" "$out/marks-stdlib/$file"
    changed=$((changed + 1))
done < <(tail -n +2 tools/descriptor-trusted-only.tsv)
[[ $changed == "$listed" ]] || fail "$changed marks were put back to a warning, not $listed"
marks_pass || fail "the marks check does not pass once every mark is restored"
# The check also finds a declaration that is in no list: a public function, a method whose header runs over lines and a class field
# that take or hold a descriptor number, planted unmarked in a copy, are each refused by name; private ones are not looked at.
planted=abla/sys/linux/net/entry.ab
for plant in 'fun plantedRead(descriptor: int): int = 0|plantedRead' \
    $'fun TcpConnection.plantedSend(\n    text: string,\n    targetDescriptor: int\n): int = 0|TcpConnection.plantedSend' \
    $'class PlantedHolder(\n    val label: string,\n    var fd: int\n)|PlantedHolder'; do
    { cat "stdlib/$planted"; printf '\n%s\n' "${plant%|*}"; } > "$out/marks-stdlib/$planted"
    status=0
    message=$(tools/check-descriptor-marks.sh "$out/marks-stdlib" 2>&1 > /dev/null) || status=$?
    [[ $status == 1 && $message == "descriptor marks: takes or holds a descriptor number, with no mark and no exemption: $planted:${plant##*|} " ]] ||
        fail "the unmarked ${plant##*|} was not found: status $status, $message"
done
{ cat "stdlib/$planted"; printf '\nprivate fun plantedPrivate(descriptor: int): int = 0\n'; } > "$out/marks-stdlib/$planted"
marks_pass || fail "the marks check looked at a private function"
cp "stdlib/$planted" "$out/marks-stdlib/$planted"
# An exemption whose declaration is gone is refused too (the list cannot keep a stale reason).
sed '/^fun DnsAsyncResolver.receive(/s/(descriptor: int)/(socket: string)/' stdlib/abla/dns/async/entry.ab > "$out/marks-stdlib/abla/dns/async/entry.ab"
status=0
message=$(tools/check-descriptor-marks.sh "$out/marks-stdlib" 2>&1 > /dev/null) || status=$?
[[ $status == 1 && $message == "descriptor marks: an exemption that no declaration matches: abla/dns/async/entry.ab:DnsAsyncResolver.receive " ]] ||
    fail "a stale exemption was not found: status $status, $message"
cp stdlib/abla/dns/async/entry.ab "$out/marks-stdlib/abla/dns/async/entry.ab"
marks_pass || fail "the marks check does not pass once the plants are gone"

# refused <name> <expected errors, one per line, sorted>: the program's errors are exactly these.
refused() {
    local found
    rm -f "$out/$1"
    build "$root/stdlib" "$1"
    [[ $status != 0 ]] || fail "$1 built"
    [[ ! -e "$out/$1" ]] || fail "$1 was refused but wrote its output"
    ! grep '^warning' "$out/$1.log" > /dev/null || fail "$1 warned: $(grep -m2 '^warning' "$out/$1.log")"
    # (Every error line counts. Only its last `@<position>` is dropped, so one of another form doesn't match.)
    found=$(sed -nE '/^error/{s/^error\[([A-Z_]+)\]: /\1 /;s/@[0-9]+$//;p;}' "$out/$1.log" | sort)
    [[ $found == "$2" ]] || fail "$1: the errors differ: $(diff <(echo "$2") <(echo "$found") | head -8)"
    # (What refuses a use now, not when.)
    ! grep -E 'from [0-9]+\.[0-9]+\.[0-9]+|later release' "$out/$1.log" > /dev/null || fail "$1 gives a release: $(head -6 "$out/$1.log")"
}
trust() { printf 'E_SEMANTIC native.trust:%s\n' "$@" | sort; }
names() { awk -F'\t' -v pattern="$1" 'NR > 1 && $2 ~ pattern { print $3 }' tools/descriptor-trusted-only.tsv; }
# Every listed class, and five descriptor field writes; then every listed function.
mapfile -t classes < <(names class$)
mapfile -t functions < <(names fun$)
refused descriptor-forge "$(trust "${classes[@]}" TcpConnection.descriptor TcpConnection.descriptor TcpConnection.descriptor \
    HostedTcpConnection.descriptor DeviceConnection.descriptor)"
refused descriptor-call "$(trust "${functions[@]}")"
# A value, an aliased import, a generic (its own body and its instance), a lambda, a method, an extension's field write, another
# module and compile-time code.
refused descriptor-routes "$(trust linuxWrite TcpConnection linuxFileSync linuxFileSync linuxSocketPendingError \
    linuxTcpCloseDescriptor HostedTcpConnection.descriptor SocketPoller linuxReadSize HostSocket)"
# Each of the listed errors gives its own listed help (the first help line after it, before the next error), and a field write gives its own.
helps() { awk '/^error\[/ { name = $0; sub(/^error\[[A-Z_]+\]: native\.trust:/, "", name); sub(/@[0-9]+$/, "", name); next }
    /^help: / && name != "" { sub(/^help: /, ""); print name "\t" $0; name = "" }' "$@"; }
[[ $(helps "$out/descriptor-forge.log" "$out/descriptor-call.log" | grep -vE $'^[A-Za-z]+\\.descriptor\t' | sort) == \
    "$(awk -F'\t' 'NR > 1 { print $3 "\t" $4 }' tools/descriptor-trusted-only.tsv | sort)" ]] ||
    fail "the errors do not give the listed help: $(diff <(helps "$out/descriptor-forge.log" "$out/descriptor-call.log" | sort) \
        <(awk -F'\t' 'NR > 1 { print $3 "\t" $4 }' tools/descriptor-trusted-only.tsv | sort) | head -6)"
grep -F '`TcpConnection`'"'"'s own functions change its fields' "$out/descriptor-forge.log" > /dev/null ||
    fail "descriptor-forge: no help for a field write"
grep -qxF "help: \`TcpConnection\`'s own functions change its fields (they rely on them); write \`descriptor\` only in a trusted function or a small trusted block that preserves the type's invariants" \
    "$out/descriptor-forge.log" || fail "descriptor-forge: no help for a bounded field write"
# The same uses in trusted functions are accepted (descriptor-release, below: the opening functions, release() and a placeholder).
# The case uses each of the listed ones, outside comments, and commenting out any one of them is caught.
unused() { # <source>: the listed names it doesn't use, one per line. A method `Owner.name` is used as `owner.name(`, on a receiver named
    # after its type (descriptor-trusted.ab's `members`).
    comm -23 <(tail -n +2 tools/descriptor-trusted-only.tsv | cut -f3 | sort) \
        <(sed 's|//.*||' "$1" | grep -oE '([A-Za-z_][A-Za-z0-9_]*\.)?[A-Za-z_][A-Za-z0-9_]*\(' | tr -d '(' |
            awk '{ print; if (index($0, ".") > 0) { print toupper(substr($0, 1, 1)) substr($0, 2); sub(/^.*\./, ""); print } }' | sort -u)
}
[[ -z $(unused "$cases/descriptor-trusted.ab") ]] || fail "descriptor-trusted.ab doesn't use: $(unused "$cases/descriptor-trusted.ab" | tr '\n' ' ')"
while IFS=$'\t' read -r _ _ name _; do
    # (`Owner.name` is commented out where `owner.name(` is called: the receiver is named after the type, in lower camel case.)
    use=$name
    case $name in *.*) use="$(printf '%s' "${name%%${name#?}}" | tr 'A-Z' 'a-z')${name#?}" ;; esac
    sed -E "/(^|[^A-Za-z0-9_])${use//./\\.}\(/s|^|//|" "$cases/descriptor-trusted.ab" > "$out/descriptor-unused.ab"
    [[ $(unused "$out/descriptor-unused.ab") == "$name" ]] || fail "$name: its missing use in descriptor-trusted.ab is not caught"
done < <(tail -n +2 tools/descriptor-trusted-only.tsv)
build "$root/stdlib" descriptor-trusted
[[ $status == 0 ]] || fail "descriptor-trusted was refused: $(head -4 "$out/descriptor-trusted.log")"
! grep 'native.trust' "$out/descriptor-trusted.log" > /dev/null || fail "descriptor-trusted warned: $(head -3 "$out/descriptor-trusted.log")"
[[ $("$out/descriptor-trusted") == "wrapped -3" ]] || fail "descriptor-trusted did not print 'wrapped -3'"
# The programs below use the modules that keep descriptor numbers in their slots (http/event, websocket/event, dns/async, net/hosted,
# tls/pure); the standard library's own uses are in trusted functions.
for program in tests/cases/modules/bytes.ab tests/cases/modules/linux-net.ab tests/cases/modules/http-async.ab \
    tests/cases/modules/http-event.ab tests/cases/modules/websocket-event.ab tests/cases/modules/dns-async.ab \
    tests/cases/modules/hosted-network.ab tests/cases/modules/tls.ab tests/cases/modules/websocket-server.ab \
    tests/cases/secure-fs/main.ab; do
    name=$(basename "$program" .ab)
    "$compiler" build "$program" -o "$out/stdlib-$name" --fast --no-cache > "$out/stdlib-$name.log" 2>&1 ||
        fail "$program did not build: $(head -3 "$out/stdlib-$name.log")"
    ! grep -q 'native.trust' "$out/stdlib-$name.log" || fail "$program warns about the standard library's own uses: $(grep -m2 -A1 native.trust "$out/stdlib-$name.log")"
done

# Phase "error" (the standard library as it is: every marker is at "error").
for refused in plain-call:nativePointerAddress constructor:NativeByteBuffer reference:nativePointerAddress \
    compile-time:nativePointerAddress plain-syscall:linuxSyscall1 field-write:NativeByteBuffer.closed \
    field-extension:NativeByteBuffer.closed memory-reset:memoryReset memory-reset:memoryCheckpoint; do
    IFS=: read -r name what <<< "$refused"
    build "$root/stdlib" "$name"
    [[ $status != 0 ]] || fail "$name built with the marker at error"
    grep -q "native.trust:$what" "$out/$name.log" || fail "$name: no native.trust:$what: $(head -4 "$out/$name.log")"
done
grep -q 'help: .*scope allocations with region { }' "$out/memory-reset.log" || fail "memory-reset: no region help: $(head -5 "$out/memory-reset.log")"
grep -q 'help: allocate one with nativeByteBuffer(capacity)' "$out/constructor.log" || fail "constructor: no factory help: $(head -5 "$out/constructor.log")"
grep -q 'help: wrap the call in a trusted function' "$out/plain-call.log" || fail "plain-call: no help: $(head -5 "$out/plain-call.log")"
grep -q 'help: call the abla/sys wrapper' "$out/plain-syscall.log" || fail "plain-syscall: no help: $(head -5 "$out/plain-syscall.log")"
grep -q 'help: .NativeByteBuffer.'"'"'s own functions change its fields' "$out/field-write.log" || fail "field-write: no help: $(head -5 "$out/field-write.log")"
[[ $(grep -c 'native.trust:NativeByteBuffer.closed' "$out/field-extension.log") -ge 2 ]] ||
    fail "field-extension: the write by this. and by the bare name are not both refused: $(head -6 "$out/field-extension.log")"
# The classes that own raw memory, or whose fields trusted code writes at, and the string wipes (decision #165): made, written or
# called from ordinary code, each is refused.
build "$root/stdlib" sealed-memory
[[ $status != 0 ]] || fail "sealed-memory built"
for what in ByteBuffer.stage ByteBuffer.staged AesKey AesGcmKey RsaPrivateKey Keccak Keccak.closed LlvmOrcSession.closed \
    LlvmOrcGeneration.closed cryptoWipeString tlsWipe TlsIdentityKeys Sha256Stream Sha256Stream.pending TlsStoredTicket TlsTicketState; do
    grep "error\[E_SEMANTIC\]: native.trust:$what\($\|@\|:\)" "$out/sealed-memory.log" > /dev/null ||
        fail "sealed-memory: $what is not refused: $(head -4 "$out/sealed-memory.log")"
done
# A field the class changes in place, read from code that is not trusted (#1309, decision #193 A: `@__abla_trusted_fields("stage")`): the
# read of ByteBuffer's stage is refused with the read help; the same read in a trusted function, and reads of the other fields and of the
# staged bytes from ordinary code, are accepted, and the staged text taken before an append is unchanged after it.
build "$root/stdlib" stage-read
[[ $status != 0 ]] || fail "stage-read built"
grep "error\[E_SEMANTIC\]: native.trust:ByteBuffer.stage\($\|@\|:\)" "$out/stage-read.log" > /dev/null ||
    fail "stage-read: the read of ByteBuffer.stage is not refused: $(head -4 "$out/stage-read.log")"
grep -q 'help: .ByteBuffer.stage. is for trusted code' "$out/stage-read.log" ||
    fail "stage-read: no read help: $(head -5 "$out/stage-read.log")"
build "$root/stdlib" trusted-stage-read
[[ $status == 0 ]] || fail "trusted-stage-read was refused: $(head -4 "$out/trusted-stage-read.log")"
! grep -q 'native.trust' "$out/trusted-stage-read.log" || fail "trusted-stage-read warned: $(head -3 "$out/trusted-stage-read.log")"
[[ $("$out/trusted-stage-read") == "staged ab piece ab count 4 at 4 capacity true" ]] ||
    fail "trusted-stage-read printed $("$out/trusted-stage-read" 2>&1 | head -2)"
# The addresses of an AES key's schedule and of a GCM state's secret storage (`@__abla_trusted_fields("memory")`, and the
# state's address functions trusted-only): refused from ordinary code, read in a trusted function.
build "$root/stdlib" aes-key-memory
[[ $status != 0 ]] || fail "aes-key-memory built"
grep "error\[E_SEMANTIC\]: native.trust:AesKey.memory\($\|@\|:\)" "$out/aes-key-memory.log" > /dev/null ||
    fail "aes-key-memory: the read of AesKey.memory is not refused: $(head -4 "$out/aes-key-memory.log")"
build "$root/stdlib" gcm-state-address
[[ $status != 0 ]] || fail "gcm-state-address built"
grep "error\[E_SEMANTIC\]: native.trust:AesGcmState.h\($\|@\|:\)" "$out/gcm-state-address.log" > /dev/null ||
    fail "gcm-state-address: AesGcmState.h is not refused: $(head -4 "$out/gcm-state-address.log")"
build "$root/stdlib" trusted-aes-memory
[[ $status == 0 ]] || fail "trusted-aes-memory was refused: $(head -4 "$out/trusted-aes-memory.log")"
[[ $("$out/trusted-aes-memory") == "trusted aes addresses true" ]] ||
    fail "trusted-aes-memory printed $("$out/trusted-aes-memory" 2>&1 | head -2)"
# The TLS machines' key material is private to their modules (decision #165): code outside can neither read nor set it, so it cannot
# give a machine a string of its own to wipe.
build "$root/stdlib" machine-secrets
[[ $status != 0 ]] || fail "machine-secrets built"
for what in TlsClient.handshakeSecret TlsClient.keyPairs TlsClient.masterSecret TlsServer.master TlsServer.v12Pair TlsServer.ticketMaster; do
    grep "error\[E_SEMANTIC\]: name.private:$what:" "$out/machine-secrets.log" > /dev/null ||
        fail "machine-secrets: $what is not private: $(head -4 "$out/machine-secrets.log")"
done
# abla/simd's byte-lane address functions and ByteBuffer.stageReserve (decision #130 A, e6 S2 and S2a): a call and a reference from code
# that is not trusted are refused; the raw lane intrinsics, which skip .get's and .with's index check, are private to abla/simd (S3).
build "$root/stdlib" raw-lanes
[[ $status != 0 ]] || fail "raw-lanes built"
for what in ByteBuffer.stageReserve u8x16.storeAddress; do
    grep "error\[E_SEMANTIC\]: native.trust:$what\($\|@\|:\)" "$out/raw-lanes.log" > /dev/null ||
        fail "raw-lanes: $what is not refused: $(head -4 "$out/raw-lanes.log")"
done
[[ $(grep -c 'error\[E_SEMANTIC\]: native.trust:u8x16LoadAddress\($\|@\|:\)' "$out/raw-lanes.log") -ge 2 ]] ||
    fail "raw-lanes: the call and the reference to u8x16LoadAddress are not both refused: $(head -6 "$out/raw-lanes.log")"
grep -q 'help: load from a string with u8x16Load' "$out/raw-lanes.log" || fail "raw-lanes: no help: $(head -5 "$out/raw-lanes.log")"
build "$root/stdlib" lane-index
[[ $status != 0 ]] || fail "lane-index built"
for what in ablaSimd_with_u8x16 ablaSimd_get_u8x16 ablaSimd_get_u64x8 ablaSimd_with_f32x4; do
    grep "error\[E_SEMANTIC\]: name.private:$what\($\|@\|:\)" "$out/lane-index.log" > /dev/null ||
        fail "lane-index: $what is not private: $(head -4 "$out/lane-index.log")"
done
build "$root/stdlib" trusted-lanes
[[ $status == 0 ]] || fail "trusted-lanes was refused: $(head -4 "$out/trusted-lanes.log")"
[[ $("$out/trusted-lanes") == "lanes 104 88 7 65" ]] || fail "trusted-lanes did not print 'lanes 104 88 7 65': $("$out/trusted-lanes" 2>&1 | head -2)"
for accepted in trusted-call open trusted-syscall trusted-field caller-strings descriptor-release; do
    build "$root/stdlib" "$accepted"
    [[ $status == 0 ]] || fail "$accepted was refused: $(head -4 "$out/$accepted.log")"
    ! grep -q 'native.trust' "$out/$accepted.log" || fail "$accepted warned: $(head -3 "$out/$accepted.log")"
    "$out/$accepted" > "$out/$accepted.out" || fail "$accepted did not run"
done
[[ $(cat "$out/descriptor-release.out") == $'released true\nadopted true\nclosed true\nplaceholder true' ]] ||
    fail "descriptor-release: $(head -4 "$out/descriptor-release.out")"

# Member calls (no extension function of the standard library is marked outside abla/kernel, so a copy adds two probes):
# a marked extension function called as a method, a marked operator function used as an operator and a method of a value
# from an aliased import are refused (they reach the declaration by a member call, not a plain call); the same calls in a
# trusted function are accepted. A method is not a value, a type alias names no class and indexing is no operator
# function, so those routes do not exist.
mkdir -p "$out/probe-stdlib"
cp -R stdlib/. "$out/probe-stdlib/"
cat >> "$out/probe-stdlib/abla/unsafe/memory/entry.ab" <<'PROBE'

/** A probe for the trusted-only check on member calls. */
@__abla_trusted_only("error: call the probe's checked form")
trusted fun NativeByteBuffer.trustedOnlyProbe(index: int): int = index + this.capacity

/** A probe for the trusted-only check on operators. */
@__abla_trusted_only("error: call the probe's checked form")
operator fun NativeByteBuffer.plus(index: int): int = index + this.capacity
PROBE
for refused in member-call:native.trust:NativeByteBuffer.trustedOnlyProbe member-operator:native.trust:NativeByteBuffer.plus \
    member-alias:native.trust:NativeByteBuffer.trustedOnlyProbe alias-call:native.trust:nativePointerAddress \
    member-value:member:NativeByteBuffer.trustedOnlyProbe \
    type-alias:type.underlying:Bytes indexer:operator.declaration:Box.get; do
    IFS=: read -r name rule what <<< "$refused"
    build "$out/probe-stdlib" "$name"
    [[ $status != 0 ]] || fail "$name built"
    grep -q "error\[E_SEMANTIC\]: $rule:$what" "$out/$name.log" || fail "$name: no $rule:$what: $(head -4 "$out/$name.log")"
done
# The refused operator declaration is placed at its line, not only named.
grep -A2 'operator.declaration:Box.get' "$out/indexer.log" | grep -- '--> .*indexer.ab:6:' > /dev/null ||
    fail "indexer: operator.declaration has no position: $(head -4 "$out/indexer.log")"
grep -q "help: call the probe's checked form" "$out/member-call.log" || fail "member-call: no help: $(head -5 "$out/member-call.log")"
build "$out/probe-stdlib" trusted-member
[[ $status == 0 ]] || fail "trusted-member was refused: $(head -4 "$out/trusted-member.log")"
[[ $("$out/trusted-member") == 19 ]] || fail "trusted-member did not print 19"

# The marker on a program's own declaration.
build "$root/stdlib" reserved
[[ $status != 0 ]] && grep -q 'annotation.reserved:__abla_trusted_only' "$out/reserved.log" ||
    fail "reserved: status $status: $(head -3 "$out/reserved.log")"
echo "unsafe trusted-only: $count marks agree with the lists; warn phase warns and builds, the standard library does not warn; the $listed descriptor declarations are refused and accepted in trusted code; at error a call, a constructor, a reference, a raw system call and a member call or operator reaching a marked extension are refused, trusted code, factories, checked methods and abla/sys's wrappers are not; the marker is the standard library's"
