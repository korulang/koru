#!/bin/bash
set -eu
test "$(grep -c 'inline fn __koru_guarded_rem' output_emitted.zig)" = 3
# A single reduction at equality would leave the first field at 7.
test "$(./output)" = "0 -2 1"

root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
# The shortest span changes owners. All three updates must read their
# own field, and their first signed additions must still run.
sed -e 's/3\.\.16/3..4099/' -e 's/state.value + 5/5 + state.value/' \
    -e 's/state.debt + 0/state.debt + 7/' -e 's/state.large + 0/state.large + 13/' "$root/input.k" >independent.k
for source in independent coupled; do
    if [ "$source" = independent ]; then
        cp independent.k input.k
    else
        sed 's/state.debt + 7/state.value + 7/' independent.k >input.k
    fi
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    if [ "$source" = independent ]; then
        grep -q 'const __koru_joint_ok' output_emitted.zig
    elif grep -q '__koru_joint_ok' output_emitted.zig; then
        exit 1
    fi
    ./output >actual
    KORU_COLLAPSE_OFF=1 "$root/backend" output
    ./output >expected
    diff -u expected actual
done

# The other two counters reach the exact signed endpoints after 100 steps.
cat >counter.k <<'KORU'
import std/io
capture { x: -18[i64], y: 9223372036854775707[i64], z: -9223372036854775508[i64] }
! as c |> for(101..201)
    ! each i |> captured { x: @rem(c.x + 3, @as(i64, @intCast(i))), y: 1 + c.y, z: c.z - 3 }
| captured r |> std/io:print.ln("{{ r.x:d }} {{ r.y:d }} {{ r.z:d }}")
KORU
for update in '1 + c.y' '1 + c.x' '1 - c.y'; do
    sed "s/1 + c.y/$update/" counter.k >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    if [ "$update" = '1 + c.y' ]; then
        grep -q 'const __koru_joint_ok' output_emitted.zig
    elif grep -q '__koru_joint_ok' output_emitted.zig; then
        exit 1
    fi
    ./output >actual
    KORU_COLLAPSE_OFF=1 "$root/backend" output
    ./output >expected
    diff -u expected actual
done
