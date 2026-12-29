#!/usr/bin/env bash
# Damaged discovery summaries and native metadata are silent cache misses.
set -euo pipefail
export LC_ALL=C
compiler=${1:-build/ablac.bin}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
cd "$(dirname "$0")/.."
work=$PWD/build/cache-record-recovery
rm -rf "$work"
mkdir -p "$work"
unset ABLA_COMPILER_MEMORY_TRACE ABLA_KEEP_LLVM_TEXT
export ABLA_CACHE_DIR=$work/cache
fail() { echo "cache recovery: $*" >&2; exit 1; }
compile() {
    "$compiler" build "$work/main.ab" --fast --no-debug -o "$work/$1" >"$work/$1.log" 2>&1 ||
        { cat "$work/$1.log" >&2; fail "build $1 failed"; }
    [[ ! -s $work/$1.log ]] || { cat "$work/$1.log" >&2; fail "unexpected diagnostics from $1"; }
}
# Save two valid entries for different sources at the same path.
for version in 41 42; do
    printf 'fun main: int = %s\n' "$version" > "$work/main.ab"
    compile "program-$version"
    status=0
    "$work/program-$version" || status=$?
    [[ $status == "$version" ]] || fail "wrong reference $version"
    records=("$ABLA_CACHE_DIR"/native-*.source)
    [[ ${#records[@]} == 1 && -s ${records[0]} ]] || fail 'missing native metadata'
    find "$ABLA_CACHE_DIR" -name '*.discovery' -exec grep -aFl "$work/main.ab" {} + > "$work/matches"
    [[ $(wc -l < "$work/matches") == 1 ]] || fail 'ambiguous discovery record'
    discovery=$(cat "$work/matches")
    native=${records[0]}
    cp "$discovery" "$work/discovery.$version"
    cp "$native" "$work/native.$version"
    cp "${native%.source}.o" "$work/object.$version"
    if [[ $version == 41 ]]; then mv "$ABLA_CACHE_DIR" "$work/old"; fi
done
object=${native%.source}.o
for kind in discovery native object; do
    record=${!kind}
    good=$work/$kind.42
    old=$work/$kind.41
    size=$(wc -c < "$good")
    for mode in other empty truncated zeros stale flipped concurrent; do
        case $mode in
            empty|concurrent) : >"$record" ;;
            truncated) head -c "$((size - 1))" "$good" >"$record" ;;
            zeros) head -c "$size" /dev/zero >"$record" ;;
            stale)
                # Overlay an interior block of old data without altering the file length.
                dd if="$old" of="$record" bs=1 count=64 seek="$((size / 2 - 32))" conv=notrunc 2>/dev/null ;;
            flipped)
                offset=$((size / 2))
                byte=$(od -An -tu1 -j "$offset" -N1 "$good")
                printf "\\$(printf '%03o' "$((byte ^ 1))")" | dd of="$record" bs=1 seek="$offset" conv=notrunc 2>/dev/null ;;
            other) cp "$old" "$record" ;;
        esac
        ! cmp -s "$record" "$good" || fail "$kind $mode did not change the record"
        if [[ $mode == concurrent ]]; then
            compile first & one=$!
            compile second & two=$!
            wait "$one"
            wait "$two"
            cmp "$work/program-42" "$work/first"
            cmp "$work/program-42" "$work/second"
        else
            compile recovered
            cmp "$work/program-42" "$work/recovered"
        fi
        cmp "$good" "$record" || fail "$kind $mode was not rebuilt"
    done
done
echo 'cache recovery: discovery, metadata and object rejected six kinds of damage and concurrent builds agreed'

source tools/cache-member-recovery.sh
for kind in native native-jit; do
    export ABLA_CACHE_DIR=$work/$kind-units
    fixture=tests/cases/modules/collections.ab
    args=(--fast)
    if [[ $kind == native-jit ]]; then
        fixture=tests/cases/compile-eval-jit/scalars.ab
        args=()
    fi
    compile_units() {
        ABLA_COMPILE_EVAL=jit ABLA_CODEGEN_UNITS=4 ABLA_CODEGEN_UNITS_MINIMUM=1 \
            "$compiler" build "$fixture" --no-cache --no-debug "${args[@]}" -o "$work/unit-program"
    }
    recover_units() {
        compile_units && cmp "$work/unit-program" "$work/unit-reference"
    }
    compile_units
    cp "$work/unit-program" "$work/unit-reference"
    units=("$ABLA_CACHE_DIR"/codegen/*.o)
    [[ ${#units[@]} -gt 1 ]] || fail "no $kind units"
    check_cache_member "${units[0]}" "${units[1]}" recover_units
    check_cache_member "${units[0]}.check" "${units[1]}.check" recover_units
done
echo 'cache recovery: native and compile-time JIT units repaired'

# A whole valid lookup for another environment must miss too. Force the
# host lookup even in a toolchain with bundled builtins.
if [[ $(uname -sm) == 'Linux x86_64' ]]; then
    unset ABLA_COMPILER_RT_BUILTINS ABLA_STDLIB
    export ABLA_SYSROOT=$work/sysroot ABLA_CACHE_DIR=$work/link-cache
    mkdir "$ABLA_SYSROOT" "$work/first-bin" "$work/second-bin"
    cp -R stdlib runtime "$ABLA_SYSROOT/"
    for index in first second; do
        ln -s "$(command -v clang)" "$work/$index-bin/clang"
        PATH="$work/$index-bin:$PATH" compile "$index-link"
    done
    lookups=("$ABLA_CACHE_DIR"/link/runtime-library-*)
    [[ ${#lookups[@]} == 2 ]] || fail 'missing runtime library records'
    recover_lookup() {
        PATH="$work/first-bin:$PATH" compile first-repaired &&
            PATH="$work/second-bin:$PATH" compile second-repaired &&
            cmp "$work/first-link" "$work/first-repaired" && cmp "$work/second-link" "$work/second-repaired"
    }
    check_cache_member "${lookups[0]}" "${lookups[1]}" recover_lookup
    echo 'cache recovery: compiler runtime lookup repaired'

    # Keep two valid clang probes. The second explicitly suppresses the
    # build ID, so a misplaced command could link successfully.
    export ABLA_LINK_BUILTIN=0 ABLA_CACHE_DIR=$work/probes
    real_clang=$(command -v clang)
    for index in first second; do
        rm "$work/$index-bin/clang"
        cat >"$work/$index-bin/clang" <<'SH'
#!/usr/bin/env bash
for arg; do
    if [[ $arg == '-###' ]]; then
        echo probe >> "$PROBE_LOG"
        if [[ $0 == */second-bin/* ]]; then set -- "$@" -Wl,--build-id=none; fi
        break
    fi
done
exec "$REAL_CLANG" "$@"
SH
        chmod +x "$work/$index-bin/clang"
        export REAL_CLANG=$real_clang PROBE_LOG=$work/clang.calls
        PATH="$work/$index-bin:$PATH" compile "$index-probe"
    done
    probes=("$ABLA_CACHE_DIR"/link/[0-9]*)
    [[ ${#probes[@]} == 2 && $(wc -l <"$PROBE_LOG") == 2 ]] || fail 'missing link probes'
    recover_probe() {
        PATH="$work/first-bin:$PATH" compile first-retry &&
            PATH="$work/second-bin:$PATH" compile second-retry &&
            cmp "$work/first-probe" "$work/first-retry" && cmp "$work/second-probe" "$work/second-retry"
    }
    recover_probe
    [[ $(wc -l <"$PROBE_LOG") == 2 ]] || fail 'warm links asked clang again'
    check_cache_member "${probes[0]}" "${probes[1]}" recover_probe
    [[ $(wc -l <"$PROBE_LOG") == 8 ]] || fail 'a damaged command did not reprobe exactly once'
    echo 'cache recovery: damaged and swapped linker commands reprobed'
fi

# Compare streamed and in-memory keys for binary data on both sides of
# a block boundary and all final partial words. A short read must miss.
cat >"$work/chunks.ab" <<'AB'
import "../../src/cache_content.ab"
import "../../src/ct_tier.ab"
import "abla/sys/linux/fs"

trusted fun main: int {
    val path = "build/cache-record-recovery/data"
    val bytes = Path("build/cache-record-recovery/input").readText()
    if (bytes.size < 131080) return 1
    for (n in [1, 65535, 65536, 65537, 131072, 131073, 131074, 131075, 131076, 131077, 131078, 131079]) {
        val content = bytes.slice(0, n)
        if (!Path(path).writeText(content)) return 2
        if (bootstrapCacheContentKey(path, n) != ctContentKey(content)) return 3
        if (bootstrapCacheContentKey(path, n + 1) != "") return 4
    }
    0
}
AB
node -e 'process.stdout.write(Buffer.from(Array.from({ length: 131080 }, (_, i) => (i * 37 + (i >> 10)) & 255)))' >"$work/input"
"$compiler" build "$work/chunks.ab" --fast --no-cache -o "$work/chunks"
"$work/chunks"
echo 'cache recovery: streamed keys match ctContentKey'
