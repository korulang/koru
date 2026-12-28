#!/usr/bin/env bash
set -eu
trace=$(mktemp)
trap 'rm -f "$trace"' EXIT
./output > "$trace" 2>&1 || { cat "$trace"; exit 1; }
# Project the live cursors and effects, keeping the order of the interrupt.
sed -n '/^case overlap$/,/^case delivery$/p' "$trace" |
    grep -E '^(state|take|exit|enter|settle) ' |
    diff -u - /dev/fd/3 3<<'END'
enter siege
enter hold
enter upon_us
state siege hold upon_us
exit upon_us
enter upon_her
state siege hold upon_her
exit hold
enter escort
state siege escort upon_her
state siege escort upon_her
take loss
exit upon_her
exit escort
exit siege
enter harvester_lost
exit harvester_lost
settle harvester_lost 0.4
END
grep -Fx 'wait siege hold complete=true live=escort' "$trace"
grep -Fx 'wait siege upon_us complete=true live=upon_her' "$trace"
grep -Fx 'guard siege loss lost=true' "$trace"
grep -Fx 'guard siege loss down=true' "$trace"
grep -Fx 'settle delivered 1' "$trace"
grep -Fx 'settle approved 1' "$trace"
grep -Fx 'caught premature exit' "$trace"
test "$(grep -c '^settle ' "$trace")" = 6
koruc "${KORU_INPUT:-input.kz}" learn app/hsm:step 2>&1 | grep -F 'A completed root can still have a live child.'
grep '^tap ' "$trace" | diff -u - /dev/fd/3 3<<'END'
tap advance upon_us
tap advance hold
tap take loss
tap advance upon_us
tap advance hold
tap finish upon_her
tap take delivery
tap advance upon_us
tap take delivery
tap advance upon_us
tap take loss
tap finish payment
tap take release
tap finish payment
tap take cancel
END
# A decision must precede the action it selected, including on parent turns.
awk '/^tap / {
    expected = ($2 == "take" ? "take " : "exit ") $3
    if (getline <= 0 || $0 != expected) exit 1
}' "$trace"
