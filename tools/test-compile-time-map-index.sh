#!/usr/bin/env bash
# The compile-time evaluator finds a string or integer key of a Map of more than 32 keys through an index (eval.ab, bootstrapEvalMapIndexEntry); it
# compared the key with each one before, so a `$json` object of 20000 keys spent three quarters of its build there.
#
# Random sets, gets, removes, takes and clears on Maps of both kinds, one at a time and by turns, against two arrays that are scanned: each answer,
# the size and the order of the keys must agree, at compile time as at run time. ABLA_EVAL_INDEX_CHECK=1 compares each indexed answer with a scan.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/compile-time-map-index"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "compile-time map index: $*" >&2; exit 1; }

cat > "$out/main.ab" <<'AB'
import "abla/io"

// One Map, with string or with integer keys (`text`), and what it should hold.
class Model(val text: bool, val map: Map<string, int>, val numbers: Map<int, int>, val keys: array<int>, val values: array<int>) {
    fun get(key: int): int = if (this.text) this.map.get("key$key") ?? -1 else this.numbers.get(key) ?? -1

    fun has(key: int): bool = if (this.text) this.map.has("key$key") else this.numbers.has(key)

    fun set(key: int, value: int) {
        if (this.text) this.map.set("key$key", value) else this.numbers.set(key, value)
    }

    fun remove(key: int): bool = if (this.text) this.map.remove("key$key") else this.numbers.remove(key)

    fun size(): int = if (this.text) this.map.size else this.numbers.size

    fun clear() {
        if (this.text) this.map.clear() else this.numbers.clear()
    }

    fun at(key: int): int {
        for (index in 0 until this.keys.size) if (this.keys[index] == key) return index
        -1
    }

    // What differs from the arrays after an operation on `key`, "" for nothing.
    fun step(operation: int, key: int, value: int): string {
        val entry = this.at(key)
        val expected = if (entry < 0) -1 else this.values[entry]
        if (this.get(key) != expected) return "get $key"
        if (this.has(key) != (entry >= 0)) return "has $key"
        if (operation < 7) {
            this.set(key, value)
            if (entry >= 0) this.values[entry] = value
            else {
                this.keys.append(key)
                this.values.append(value)
            }
        } else if (operation < 9) {
            if (this.remove(key) != (entry >= 0)) return "remove $key"
            if (entry >= 0) {
                val _key = this.keys.takeAt(entry)
                val _value = this.values.takeAt(entry)
            }
        }
        if (this.size() != this.keys.size) return "size after $key"
        ""
    }

    fun order(): string {
        val names = this.map.keys()
        val numbers = this.numbers.keys()
        val values = if (this.text) this.map.values() else this.numbers.values()
        for (index in 0 until this.keys.size) {
            val key = this.keys[index]
            if ((if (this.text) names[index] != "key$key" else numbers[index] != key) || values[index] != this.values[index]) {
                return "order at $index"
            }
        }
        ""
    }
}

fun model(text: bool): Model = Model(text, Map(), Map(), [], [])

/** `turns`: how many operations in a row each Map gets. `removing`: whether keys are removed. */
fun compare(seed: int, count: int, turns: int, removing: bool): string {
    // (Two of each kind: a turn can go to another Map of the same keys.)
    val models = [model(true), model(false), model(true), model(false)]
    var state = seed
    var digest = 0
    for (index in 0 until count) {
        state = (state * 1103515245 + 12345) & 2147483647
        val key = (state >> 8) % 90
        state = (state * 1103515245 + 12345) & 2147483647
        val operation = if (removing) (state >> 8) % 10 else 0
        val chosen = models[index / turns % 4]
        val problem = chosen.step(operation, key, index)
        if (problem != "") return "seed $seed, operation $index: $problem"
        if (index % 97 == 0) {
            val order = chosen.order()
            if (order != "") return "seed $seed, operation $index: $order"
        }
        digest = (digest * 31 + chosen.size() * 7 + chosen.get(key) + 1) & 1073741823
    }
    for (chosen in models) {
        chosen.clear()
        chosen.set(1, 5)
        if (chosen.size() != 1 || chosen.has(2) || chosen.get(1) != 5) return "seed $seed: after clear"
    }
    "$digest"
}

// A removal, then as many keys again, without a lookup of the removed one between: the size is as before.
fun replaced(): string {
    val map: Map<string, int> = Map()
    for (index in 0 until 60) map.set("a$index", index)
    for (index in 0 until 60) if ((map.get("a$index") ?? -1) != index) return "before"
    if (map.take("a10") != 10) return "take"
    map.set("b", 100)
    for (index in 0 until 60) if ((map.get("a$index") ?? -1) != (if (index == 10) -1 else index)) return "a$index after"
    if ((map.get("b") ?? -1) != 100 || map.has("a10")) return "b after"
    "same"
}

fun all(): string = "${compare(1, 900, 1, true)} ${compare(2, 1600, 40, true)} ${compare(3, 2400, 300, true)} ${compare(4, 1600, 200, false)} ${replaced()}"

compile fun allCompiled(): string = all()

val compiled = #allCompiled()

fun main: int {
    val now = all()
    println(compiled)
    if (compiled == now) 0 else 1
}
AB
for mode in interp jit; do
    for check in 0 1; do
        ABLA_COMPILE_EVAL=$mode ABLA_EVAL_INDEX_CHECK=$check "$compiler" build "$out/main.ab" -o "$out/main-$mode-$check" --fast --no-cache \
            > "$out/$mode-$check.log" 2>&1 || { cat "$out/$mode-$check.log" >&2; fail "the $mode build with check $check failed"; }
        ! grep -F 'eval.index-check' "$out/$mode-$check.log" >&2 || fail "an index and a scan differ"
        "$out/main-$mode-$check" > "$out/$mode-$check.txt" || { cat "$out/$mode-$check.txt" >&2; fail "compile time and run time differ ($mode)"; }
        grep -Eq '^[0-9]+ [0-9]+ [0-9]+ [0-9]+ same$' "$out/$mode-$check.txt" || { cat "$out/$mode-$check.txt" >&2; fail "a Map and its model differ ($mode)"; }
    done
done
echo "compile-time map index: 6500 random operations by turns, clears and a replaced key agree with a scan and with run time"
