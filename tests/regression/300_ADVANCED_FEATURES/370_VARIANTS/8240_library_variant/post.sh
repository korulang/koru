#!/usr/bin/env bash
set -euo pipefail
# The bare consumer and the generated test must share exactly one object.
test "$(wc -l <.zig-cache/koru-objects.jsonl)" -eq 1
grep -Fq 'twice_event.handler__native_5b_fast_5d_(' output_emitted.zig
report=$(zig test output_emitted.zig .zig-cache/o/*/koru_variant_*.o 2>&1) || { echo "$report"; exit 1; }
grep -Fq 'equivalent twice zig zig_5b_alternate_5d_ native_5b_fast_5d_...OK' <<<"$report"

# A test comparing the selected handler against itself would miss this.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed 's/value.wrapping_mul(2)/if value == 128 { 257 } else { value.wrapping_mul(2) }/' \
    .zig-cache/koru-objects.jsonl >"$work/bad.json"
python3 lib/native.py "$work/bad.json" "$work/bad.o"
if zig test output_emitted.zig "$work/bad.o" >"$work/log" 2>&1; then
    echo "missed disagreement at 128"
    exit 1
fi
grep -Fq 'expect(znative_5b_fast_5d_128 == native_5b_fast_5d_128)' "$work/log" || { cat "$work/log"; exit 1; }
deps=$(koruc input.k deps 2>&1)
grep -q native-rust <<<"$deps"
if grep -q idle-compiler <<<"$deps"; then echo "$deps"; exit 1; fi

# A top-level ./ argument is a file input too. Keep the Koru body and job
# unchanged and edit only the adapter, in the same build directory.
cp lib/native.py "$work/driver.py"
cat >"$work/input.k" <<'KORU'
import std/io
import std/target
std/target:target(native) { "emitter": "emit-object", "command": ["python3", "./driver.py"] }
pub tor twice { value: i32 } -> i32
proc twice|native { value.wrapping_mul(2) }
twice|native(value: 21): n |> std/io:print.ln("{{n:d}}")
KORU
(
    cd "$work"
    koruc input.k
    test "$(./a.out 2>&1)" = 42
    sed 's/{proc\[.body.\]}/value.wrapping_mul(3)/' driver.py >changed.py
    mv changed.py driver.py
    koruc input.k
    test "$(./a.out 2>&1)" = 63

    # The adapter is available, but its selected tool requirement is not.
    # A build must identify that requirement before running the adapter.
    cat >>input.k <<'KORU'
import std/deps
std/deps:requires.system { "variant": "native", "name": "missing-native-tool", "check": "false" }
KORU
    if koruc input.k >missing.out 2>&1; then
        echo "selected provider bypassed its tool requirement"
        exit 1
    fi
    grep -Fq 'missing-native-tool' missing.out || { cat missing.out; exit 1; }
    grep -Fq '|native' missing.out || { cat missing.out; exit 1; }
)
