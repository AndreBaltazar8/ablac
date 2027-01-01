#!/usr/bin/env bash
# AES/RSA vectors, refusals and OpenSSL CLI interop, plus software known answers on AArch64 and Wasm.
# CRYPTO_ROUNDS sets random rounds (default 30). The 2048-bit key is freshly generated; weak/PSS keys are fixtures.
set -uo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out=$project_root/build/crypto-pure
rounds=${CRYPTO_ROUNDS:-30}
rm -rf "$out"
mkdir -p "$out/keys" "$out/work"
chmod 700 "$out/keys"
cd "$project_root"
source "$project_root/tools/aarch64-test-runner.sh"
cases=tests/cases/crypto-pure

status=0
fail() { echo "FAIL $*"; status=1; }
# unhex HEXFILE OUT: write the bytes a hex string (whitespace ignored) spells.
unhex() { printf "$(tr -d '[:space:]' < "$1" | sed 's/\(..\)/\\x\1/g')" > "$2"; }
hex() { od -An -vtx1 "$1" | tr -d ' \n'; }
random_hex() { head -c "$1" /dev/urandom | od -An -vtx1 | tr -d ' \n'; }

# The programs are built as one (all.ab), with the crypto library once. $out/NAME starts the one of that name.
# heap-residue looks for the limbs of X25519's own work area, which takes --stdlib-internals: it is built alone, so the others
# still compile without that flag. What wipe-views checks depends on the optimizer: alone it gets the code a small program gets.
"$compiler" build "$cases/all.ab" -o "$out/all" --no-cache > "$out/all.build.log" 2>&1 &
all_build=$!
"$compiler" build "$cases/heap-residue.ab" -o "$out/heap-residue" --no-cache --stdlib-internals > "$out/heap-residue.build.log" 2>&1 &
residue_build=$!
"$compiler" build "$cases/wipe-views.ab" -o "$out/wipe-views" --no-cache > "$out/wipe-views.build.log" 2>&1 &
wipe_build=$!
wait "$all_build" || { cat "$out/all.build.log"; exit 2; }
wait "$residue_build" || { cat "$out/heap-residue.build.log"; exit 2; }
wait "$wipe_build" || { cat "$out/wipe-views.build.log"; exit 2; }
. "$project_root/tools/lib/case-launchers.sh"
case_launchers CRYPTO_PURE_CASE "$cases/all.ab" "$out/all" "$out" || exit 2
tool=$out/tool

# --- Vectors, on both paths, and on a CPU with neither instruction ------------------------
if "$out/vectors" tests/vectors/crypto > "$out/vectors.log" 2>&1; then
    echo "ok   vectors: $(grep -v failures "$out/vectors.log" | tr '\n' ' ')"
else
    fail vectors; tail -20 "$out/vectors.log"
fi
if CRYPTO_PURE_CASE=vectors qemu-x86_64 -cpu qemu64 "$out/all" tests/vectors/crypto > "$out/vectors-qemu.log" 2>&1; then
    grep -q '^hardware' "$out/vectors-qemu.log" && fail "qemu64 took hardware rounds"
    echo "ok   vectors under qemu64, no AES or CLMUL: $(grep -v failures "$out/vectors-qemu.log" | head -1)"
else
    fail "vectors under qemu64"; tail -20 "$out/vectors-qemu.log"
fi

# Wycheproof for the other primitives TLS uses (X25519, P-256 ECDH, ECDSA P-256/P-384, HKDF, HMAC, RSA SHA-384/512, PSS-384).
if "$out/wycheproof-tls" tests/vectors/crypto > "$out/wycheproof-tls.log" 2>&1; then
    echo "ok   wycheproof (TLS primitives): $(grep "_test.json" "$out/wycheproof-tls.log" | awk '{ n += $2 } END { print n " tests" }'), $(grep "^x25519:" "$out/wycheproof-tls.log")"
else
    fail wycheproof-tls; tail -20 "$out/wycheproof-tls.log"
fi

# Wycheproof sets the TLS test does not read: ML-KEM-768 (implicit rejection, modulus overflow), ECDSA with SHA-512 and SHA-256 on P-384, RSA PKCS#1 v1.5 decryption and OAEP at 3072 and 4096 bits.
if "$out/wycheproof-more" tests/vectors/crypto > "$out/wycheproof-more.log" 2>&1; then
    echo "ok   wycheproof (more): $(grep "_test.json" "$out/wycheproof-more.log" | awk '{ n += $2 } END { print n " cases" }')"
else
    fail wycheproof-more; tail -20 "$out/wycheproof-more.log"
fi

# Wycheproof sets for other hashes (tests/cases/crypto-pure/wycheproof-hashes.ab): HMAC with SHA-1, SHA-512 and SHA-3, HKDF with SHA-1 and SHA-512, ECDSA with SHA-3 and SHAKE, RSA-OAEP and RSASSA-PSS with other hashes and parameters (what the library does not take must fail closed), and HMAC at the block-size boundaries.
if "$out/wycheproof-hashes" tests/vectors/crypto > "$out/wycheproof-hashes.log" 2>&1; then
    echo "ok   wycheproof (hashes): $(grep "_test.json" "$out/wycheproof-hashes.log" | awk '{ n += $2 } END { print n " cases" }'), $(grep "^hmac boundaries" "$out/wycheproof-hashes.log")"
else
    fail wycheproof-hashes; tail -20 "$out/wycheproof-hashes.log"
fi

# AES-GCM and ChaCha20-Poly1305 with a random nonce (tests/cases/crypto-pure/aead-random.ab).
if "$out/aead-random" > "$out/aead-random.log" 2>&1 && grep -q '^aead random ok$' "$out/aead-random.log"; then
    echo "ok   aead with random nonces"
else
    fail aead-random; tail -20 "$out/aead-random.log"
fi

# AES-GCM's length limit (tests/cases/crypto-pure/gcm-limit.ab): aesGcmLengthValid at its boundary (2^36 - 32 bytes), and every AES-GCM entry point
# calls it before it encrypts or decrypts (read from the source: a 64 GiB text can't be made here).
gcm_limit_ok=1
"$compiler" build "$cases/gcm-limit.ab" -o "$out/gcm-limit" --no-cache --stdlib-internals > "$out/gcm-limit.build.log" 2>&1 || gcm_limit_ok=0
if [[ $gcm_limit_ok == 1 ]] && "$out/gcm-limit" > "$out/gcm-limit.log" 2>&1 && grep -q '^gcm limit ok$' "$out/gcm-limit.log"; then :; else gcm_limit_ok=0; cat "$out/gcm-limit.build.log" "$out/gcm-limit.log" 2>/dev/null | tail -20; fi
for entry in aesGcmEncryptWork aesGcmDecryptWork aesGcmSealHw aesGcmOpenWithKey; do
    body=$(awk -v name="fun $entry(" 'index($0, name) { on = 1 } on { print } on && /^}/ { exit }' stdlib/abla/crypto/aes/entry.ab)
    if [[ -z $body || $body != *'aesGcmLengthValid('* ]]; then
        echo "gcm limit: $entry does not call aesGcmLengthValid"
        gcm_limit_ok=0
    fi
done
if [[ $gcm_limit_ok == 1 ]]; then echo "ok   aes-gcm length limit"; else fail gcm-limit; fi

# Randomness after a fork and ECDSA nonces (tests/cases/crypto-pure/rng-safety.ab): a forked child and its parent draw different bytes from every source of the
# library (the control, a user-space generator, must be seen duplicated); signing never asks the random source; no private key from a zero, order or failing source.
if "$out/rng-safety" > "$out/rng-safety.log" 2>&1 && grep -q '^rng safety ok$' "$out/rng-safety.log"; then
    echo "ok   randomness after fork, ECDSA signing without the random source"
else
    fail rng-safety; tail -20 "$out/rng-safety.log"
fi

# Key residue in the heap (tests/cases/crypto-pure/heap-residue.ab): after an operation with a key, the caller's own copy wiped and two collections, no window of the key (or of the
# key xor an HMAC pad constant) is left in the process's writable memory. The control (nothing wiped) must be found, or the scan proves nothing.
residue_failed=0
for mode in aes256gcm aes256gcm-open chacha x25519 x25519-dh x25519-ladder mlkem ed25519 ed25519-pub p256 p256-pub p256-ecdh p384 hmac hmac384 hmac512 hkdf sha256-stream sha384-secret sha512-secret bignum; do
    line=$("$out/heap-residue" "$mode" 2>&1) || true
    if [[ $line != *"ok=true"*"after=0" ]]; then echo "residue: $line"; residue_failed=1; fi
done
control=$("$out/heap-residue" aes256gcm control 2>&1) || true
if [[ ! $control =~ after=[1-9] ]]; then echo "residue control not found: $control"; residue_failed=1; fi
control=$("$out/heap-residue" bignum control 2>&1) || true
if [[ ! $control =~ after=[1-9] ]]; then echo "bignum residue control not found: $control"; residue_failed=1; fi
control=$("$out/heap-residue" x25519-ladder control 2>&1) || true
if [[ ! $control =~ after=[1-9] ]]; then echo "x25519 ladder residue control not found: $control"; residue_failed=1; fi
if (( residue_failed == 0 )); then
    echo "ok   key residue: 21 operations (BigNumber's dropped storage among them) leave no window of their key in the heap (the controls are found)"
else
    fail key-residue
fi

# Signatures a verifier must refuse: ECDSA r or s of 0, n and above, Ed25519 S + L, RSA PKCS#1 paddings that a lax parser takes.
if "$out/signatures" tests/vectors/crypto/test-keys > "$out/signatures.log" 2>&1; then
    echo "ok   refused signatures: $(cat "$out/signatures.log")"
else
    fail signatures; tail -20 "$out/signatures.log"
fi


# SHA-3 and SHAKE: the known answers inside, the digests of prefixes of random bytes against openssl dgst, one call against pieces.
random_hex 1100 > "$out/sha3-random.hex"
unhex "$out/sha3-random.hex" "$out/sha3-random.bin"
if "$out/sha3" "$out/sha3-random.hex" > "$out/sha3.log" 2>&1 && grep -q '^crypto-pure sha3 ok$' "$out/sha3.log"; then
    mismatches=0
    checked=0
    while read -r name length digest; do
        [[ $name == crypto-pure ]] && continue
        case $name in
            sha3-256|sha3-512) expected=$(head -c "$length" "$out/sha3-random.bin" | openssl dgst "-$name" -binary | od -An -vtx1 | tr -d ' \n') ;;
            shake128|shake256) expected=$(head -c "$length" "$out/sha3-random.bin" | openssl dgst "-$name" -xoflen 300 -binary | od -An -vtx1 | tr -d ' \n') ;;
            *) fail "sha3: unknown line $name"; continue ;;
        esac
        checked=$((checked + 1))
        [[ $digest == "$expected" ]] || { mismatches=$((mismatches + 1)); echo "sha3: $name over $length bytes differs from openssl"; }
    done < "$out/sha3.log"
    if [[ $mismatches -eq 0 && $checked -gt 100 ]]; then
        echo "ok   sha3: $checked digests agree with openssl, pieces agree with one call"
    else
        fail "sha3: $mismatches of $checked digests differ from openssl"
    fi
else
    fail sha3; tail -20 "$out/sha3.log"
fi

# ML-KEM-768: the NIST ACVP vectors (key generation, encapsulation, decapsulation with altered ciphertexts, the key checks),
# the exactness of Compress's reciprocal, implicit rejection, round trips, refusals.
if "$out/mlkem" tests/vectors/crypto > "$out/mlkem.log" 2>&1; then
    echo "ok   ml-kem-768: $(grep '^vectors' "$out/mlkem.log")"
else
    fail mlkem; tail -20 "$out/mlkem.log"
fi

# PKCS#12: containers with a right MAC and contents OpenSSL cannot read are refused; a well formed one opens.
if "$out/p12" tests/vectors/crypto > "$out/p12.log" 2>&1 && grep -qx 'crypto-pure p12 ok' "$out/p12.log"; then
    echo "ok   PKCS#12: damaged containers refused, a well formed one opened"
else
    fail p12; tail -20 "$out/p12.log"
fi

# P-384: scalar 1 and 2, the refusals, and random keys against openssl (the public key of a private key, and the ECDH secret with
# a peer openssl made).
p384_args=()
p384_expected=()
p384_i=0
for _ in 1 2 3 4 5 6; do
    p384_i=$((p384_i + 1))
    p384_priv=00$(random_hex 47)
    { printf '\x30\x3e\x02\x01\x01\x04\x30'; printf "$(echo "$p384_priv" | sed 's/\(..\)/\\x\1/g')"; printf '\xa0\x07\x06\x05\x2b\x81\x04\x00\x22'; } > "$out/p384-priv.der"
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -outform DER -out "$out/p384-peer.der" 2> /dev/null
    openssl pkey -inform DER -in "$out/p384-peer.der" -pubout -outform DER -out "$out/p384-peer-pub.der" 2> /dev/null
    p384_peer=$(tail -c 97 "$out/p384-peer-pub.der" | od -An -vtx1 | tr -d ' \n')
    p384_pub=$(openssl pkey -inform DER -in "$out/p384-priv.der" -pubout -outform DER 2> /dev/null | tail -c 97 | od -An -vtx1 | tr -d ' \n')
    p384_shared=$(openssl pkeyutl -derive -keyform DER -inkey "$out/p384-priv.der" -peerform DER -peerkey "$out/p384-peer-pub.der" 2> /dev/null | od -An -vtx1 | tr -d ' \n')
    p384_args+=("$p384_priv" "$p384_peer")
    cp "$out/p384-priv.der" "$out/p384-priv-$p384_i.der"
    p384_expected+=("public $p384_pub" "shared $p384_shared")
done
if "$out/p384" "${p384_args[@]}" > "$out/p384.log" 2>&1 && grep -q '^crypto-pure p384 ok$' "$out/p384.log" &&
    [[ $(grep -E '^(public|shared) ' "$out/p384.log") == $(printf '%s\n' "${p384_expected[@]}") ]]; then
    p384_verified=0
    printf 'p384 sign test' > "$out/p384-message"
    p384_i=0
    while read -r _ p384_signature; do
        p384_i=$((p384_i + 1))
        printf "$(echo "$p384_signature" | sed 's/\(..\)/\\x\1/g')" > "$out/p384-signature"
        openssl pkey -inform DER -in "$out/p384-priv-$p384_i.der" -pubout -out "$out/p384-pub.pem" 2> /dev/null
        openssl dgst -sha384 -verify "$out/p384-pub.pem" -signature "$out/p384-signature" "$out/p384-message" > "$out/p384-verify.log" 2>&1 && p384_verified=$((p384_verified + 1))
    done < <(grep '^signature ' "$out/p384.log")
    [[ $p384_verified -eq 6 ]] || { fail "p384: openssl verified $p384_verified of 6 signatures"; cat "$out/p384-verify.log"; }
    echo "ok   p-384: scalar 1 and 2, refusals, RFC 6979 signature, ${#p384_expected[@]} outputs and $p384_verified signatures agree with openssl"
else
    fail p384; tail -20 "$out/p384.log"; printf '%s\n' "${p384_expected[@]}" | head -4
fi

# Wiping strings that share bytes: what hkdfExpand, the TLS 1.3 key derivations and the TLS 1.2 PRF and key block return is a buffer
# of its own, exactly sized (not a slice of a block), so a wipe neither zeroes another value nor leaves a bigger buffer's rest behind.
if "$out/wipe-views" > "$out/wipe-views.log" 2>&1 && grep -q '^crypto-pure wipe-views ok$' "$out/wipe-views.log"; then
    echo "ok   wipe-views: secrets returned as buffers of their own"
else
    fail wipe-views; tail -20 "$out/wipe-views.log"
fi

# --- Keys, refusals ------------------------------------------------------------------------
keys=$out/keys
# This helper generates interop keys; the dedicated keygen test still covers --fast.
ABLA_TEST_FAST_BUILDS=0 "$compiler" build tests/cases/rsa-keygen/generate.ab -o "$out/generate-rsa" --o1 --no-cache \
    > "$out/generate-rsa.build.log" 2>&1 || { cat "$out/generate-rsa.build.log"; exit 2; }
{
    cp tests/vectors/crypto/test-keys/legacy-rsa-1024.pem "$keys/k1024.pem"
    openssl rsa -in "$keys/k1024.pem" -traditional -out "$keys/k1024-traditional.pem"
    openssl pkcs8 -topk8 -nocrypt -in "$keys/k1024.pem" -outform DER -out "$keys/k1024.der"
    openssl rsa -in "$keys/k1024.pem" -traditional -outform DER -out "$keys/k1024-traditional.der"
    openssl pkcs8 -topk8 -in "$keys/k1024.pem" -passout 'pass:secret words' -out "$keys/k1024-encrypted.pem"
    openssl pkey -in "$keys/k1024.pem" -pubout -out "$keys/spki.pem"
    openssl pkey -in "$keys/k1024.pem" -pubout -outform DER -out "$keys/spki.der"
    openssl rsa -in "$keys/k1024.pem" -RSAPublicKey_out -out "$keys/rsapublic.pem"
    openssl req -x509 -new -key "$keys/k1024.pem" -days 2 -subj /CN=test -sha256 -out "$keys/certificate.pem"
    openssl x509 -in "$keys/certificate.pem" -outform DER -out "$keys/certificate.der"
    "$out/generate-rsa" "$keys/k2048.pem" || exit 2
    openssl pkey -in "$keys/k2048.pem" -pubout -out "$keys/k2048-spki.pem"
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$keys/ec.pem"
    openssl pkey -in "$keys/ec.pem" -pubout -out "$keys/ec-spki.pem"
    cp tests/vectors/crypto/test-keys/rsa-pss-2048.pem "$keys/pss.pem"
} > "$out/keys.log" 2>&1 || { fail "generating keys"; sed 's/^/     /' "$out/keys.log"; exit 1; }

if timeout 300 "$out/edge" "$keys" > "$out/edge.log" 2>&1 < /dev/null; then
    echo "ok   refusals"
else
    fail "edge (exit $?)"; tail -20 "$out/edge.log"
fi
# --- Random inputs against the openssl CLI, on both paths ------------------------------------
work=$out/work
compare() { [[ $2 == "$3" ]] || fail "$1: ours ${2:0:64} theirs ${3:0:64}"; }
sizes=(0 1 15 16 17 31 32 33 64 100 1000)
for ((round = 0; round < rounds; round++)); do
    size=${sizes[$((round % ${#sizes[@]}))]}
    path=hardware; ((round % 2)) && path=software
    head -c "$size" /dev/urandom > "$work/message"
    for bits in 128 192 256; do
        key=$(random_hex $((bits / 8)))
        iv=$(random_hex 16)
        openssl enc -aes-"$bits"-ecb -K "$key" -in "$work/message" -out "$work/theirs" 2>/dev/null
        compare "ecb-encrypt $bits" "$("$tool" ecb-encrypt "$path" "$key" "$work/message")" "$(hex "$work/theirs")"
        compare "ecb-decrypt $bits" "$("$tool" ecb-decrypt "$path" "$key" "$work/theirs")" "$(hex "$work/message")"
        openssl enc -aes-"$bits"-cbc -K "$key" -iv "$iv" -in "$work/message" -out "$work/theirs" 2>/dev/null
        compare "cbc-encrypt $bits" "$("$tool" cbc-encrypt "$path" "$key" "$iv" "$work/message")" "$(hex "$work/theirs")"
        compare "cbc-decrypt $bits" "$("$tool" cbc-decrypt "$path" "$key" "$iv" "$work/theirs")" "$(hex "$work/message")"
    done
    for spec in "sha1 k1024.pem spki.pem" "sha256 k2048.pem k2048-spki.pem"; do
        read -r hash private public <<< "$spec"
        openssl dgst -"$hash" -sign "$keys/$private" -out "$work/signature" "$work/message"
        compare "sign-$hash" "$("$tool" "sign-$hash" - "$keys/$private" "$work/message")" "$(hex "$work/signature")"
        compare "verify-$hash" "$("$tool" "verify-$hash" - "$keys/$public" "$work/message" "$work/signature")" yes
    done
    head -c $((RANDOM % 64)) /dev/urandom > "$work/secret"
    for spec in "pkcs1 rsa_padding_mode:pkcs1 rsa_padding_mode:pkcs1" \
        "oaep-sha1 rsa_padding_mode:oaep rsa_oaep_md:sha1" "oaep-sha256 rsa_padding_mode:oaep rsa_oaep_md:sha256"; do
        read -r padding first second <<< "$spec"
        options=(-pkeyopt "$first" -pkeyopt "$second")
        [[ $padding != oaep-sha256 ]] || options+=(-pkeyopt rsa_mgf1_md:sha256)
        "$tool" "encrypt-$padding" - "$keys/k2048-spki.pem" "$work/secret" > "$work/ours.hex"
        unhex "$work/ours.hex" "$work/ours"
        openssl pkeyutl -decrypt -inkey "$keys/k2048.pem" "${options[@]}" -in "$work/ours" -out "$work/back" 2>/dev/null ||
            fail "openssl refused our $padding"
        compare "encrypt-$padding" "$(hex "$work/back")" "$(hex "$work/secret")"
        openssl pkeyutl -encrypt -pubin -inkey "$keys/k2048-spki.pem" "${options[@]}" -in "$work/secret" -out "$work/theirs" 2>/dev/null || fail "openssl encryption $padding"
        compare "decrypt-$padding" "$("$tool" "decrypt-$padding" - "$keys/k2048.pem" "$work/theirs")" "$(hex "$work/secret")"
    done
done
[[ $status -ne 0 ]] || echo "ok   openssl cross-check: $rounds rounds"
# OpenSSL >= 3.2 implements deterministic implicit rejection. Use public test keys and
# invalid representatives that remain below the modulus; compare bytes, including length.
openssl_version=$(openssl version | awk '{print $2}')
if [[ $(printf '%s\n' 3.2.0 "$openssl_version" | sort -V | head -1) == 3.2.0 ]]; then
    for number in 0 1 2 3 7; do
        # The number as 256 big-endian bytes (all the numbers here fit in one byte).
        { head -c 255 /dev/zero; printf "\\$(printf '%03o' "$number")"; } > "$work/implicit"
        openssl pkeyutl -decrypt -inkey "$keys/k2048.pem" -pkeyopt rsa_padding_mode:pkcs1 -in "$work/implicit" -out "$work/implicit-openssl" 2>/dev/null || fail "openssl implicit reject $number"
        actual=$("$tool" decrypt-pkcs1 - "$keys/k2048.pem" "$work/implicit")
        compare "implicit reject $number" "$actual" "$(hex "$work/implicit-openssl")"
        compare "implicit reject stable $number" "$actual" "$("$tool" decrypt-pkcs1 - "$keys/k2048.pem" "$work/implicit")"
    done
    [[ $status -ne 0 ]] || echo 'ok   OpenSSL implicit rejection: five ciphertexts'
else
    echo "skip OpenSSL implicit rejection: $openssl_version predates 3.2"
fi


# --- Known answers elsewhere ---------------------------------------------------------------
"$out/kat-native" || fail "known answers native: $?"
"$compiler" build "$cases/wasm-build.ab" -o "$out/wasm-driver" --no-cache > "$out/wasm.log" 2>&1 || { cat "$out/wasm.log"; fail "wasm build"; }
"$out/wasm-driver" && node "$cases/run.mjs" "$out/crypto.wasm" && echo "ok   wasm under node: known answers, software" || fail "wasm"
"$compiler" build "$cases/aarch64-build.ab" -o "$out/aarch64-driver" --no-cache > "$out/aarch64.log" 2>&1 || { cat "$out/aarch64.log"; fail "aarch64 build"; }
llvm-mc -triple aarch64-linux-gnu -filetype=obj tests/cases/simd/aarch64-start.s -o "$out/aarch64-start.o"
ld.lld -static --no-pie -z notext "$out/aarch64.o" "$out/aarch64-start.o" -o "$out/aarch64"
llvm-objdump -d "$out/aarch64" > "$out/aarch64.s"
grep -q aese "$out/aarch64.s" || fail "no AESE in the AArch64 program"
if aarch64_run --cpu max -- "$out/aarch64"; then echo "ok   aarch64: known answers, hardware and software"; else fail "aarch64: check $?"; fi
tools_directory="$out/xtensa-tools"
. "$project_root/tools/xtensa-test-tools.sh"
abla_xtensa_test_prepare "$tools_directory"
if abla_xtensa_test_build "$compiler" "$tools_directory" build "$cases/object.ab" -o "$out/xtensa.o" --no-cache \
    --target-triple xtensa-esp-unknown-elf --object-format elf --emit object > "$out/xtensa.log" 2>&1; then
    echo "ok   xtensa: compiled, not run"
else
    cat "$out/xtensa.log"; fail "xtensa build"
fi

# --- What links what --------------------------------------------------------------------------
if readelf -d "$out/all" 2>/dev/null | grep -E 'libcrypto|libssl' >/dev/null; then fail "abla/crypto/rsa links OpenSSL"; else echo "ok   no OpenSSL linked"; fi
key_text=$(sed -n 2p "$keys/k1024.pem")
if grep -l -F "$key_text" "$out"/*.log > /dev/null 2>&1; then fail "a log holds key material"; fi

[[ $status -eq 0 ]] && echo "crypto-pure: ok" || echo "crypto-pure: FAILED"
exit "$status"
