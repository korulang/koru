#!/bin/bash
# Pin (CONTROL): coins/ways-shaped recursion must NOT be unrolled under
# v1 — asymmetric data-dependent decrement plus a foreign coin() call.
# Baseline census: `ways_event.handler(` = 3 (2 self + 1 main),
# `coin_event.handler(` = 1 (the call inside ways). If the pass fired on
# ways the ways census would grow to 9; a v2 lex-measure admission flips
# this pin deliberately, not silently.
set -e
wsites=$(grep -o 'ways_event\.handler(' output_emitted.zig | wc -l | tr -d ' ')
if [ "$wsites" -ne 3 ]; then
    echo "FAIL: expected baseline 3 ways_event.handler( sites, found $wsites — ways was transformed"
    exit 1
fi
csites=$(grep -o 'coin_event\.handler(' output_emitted.zig | wc -l | tr -d ' ')
if [ "$csites" -ne 1 ]; then
    echo "FAIL: expected baseline 1 coin_event.handler( site, found $csites — coin call structure changed"
    exit 1
fi
if grep -qE 'kind - 1\)?.*== 0|amount - [a-z0-9]+\)?.*== 0|\(kind - 1\) == 0' output_emitted.zig; then
    echo "FAIL: parameter-substituted guard present — ways was unrolled"
    exit 1
fi

# Release builds may share completed subproblems without peeling. Compare
# observable output (including effects) with the ordinary recursion.
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
check_memo() {
    "${KORUC:-koruc}" input.k --release=fast -o backend.zig
    KORU_COLLAPSE_OFF=1 "$root/backend" baseline
    ! grep -q __koru_memo_slots output_emitted.zig || exit 1
    ./baseline >reference
    "$root/backend" candidate
    ./candidate >actual
    cmp reference actual
    test "$(tail -1 actual)" = "$1"
    if grep -q __koru_memo_slots output_emitted.zig; then
        test "$2" = yes
    else
        test "$2" = no
    fi
}
cp "$root/${KORU_INPUT:-input.k}" input.k
check_memo 16 yes

# Compare the generated handler with independent bottom-up counts. With
# 64 slots, dropping key equality already miscounts amount 12, kind 2.
cat >>output_emitted.zig <<'ZIG'
test "memo collisions and independent top-level calls" {
    var counts = [_]i64{0} ** 131;
    counts[0] = 1;
    for ([_]usize{ 0, 1, 5, 10, 25, 50, 50 }, 0..) |step, kind| {
        if (step != 0) {
            for (step..counts.len) |i| counts[i] += counts[i - step];
        }
        var amount: i64 = -2;
        while (amount < counts.len) : (amount += 1) {
            const want: i64 = if (amount < 0) 0 else counts[@intCast(amount)];
            const got = main_module.ways_event.handler(&.{ .amount = amount, .kind = @intCast(kind) });
            try @import("std").testing.expectEqual(want, got);
        }
    }
}
ZIG
zig test output_emitted.zig -lc --test-filter 'memo collisions'
cat >input.k <<'KORU'
import std/io

pub tor step { x: i64 } -> i64
step = if(x == 0)
| then -> 2
| else -> 1

pub tor paths { width: i64, height: i64 } -> i64
paths = if(width == 0)
| then -> 1
| else |> if(height == 0)
    | then -> 1
    | else |> step(x: width): d |> paths(width: width - d, height): left |> paths(width, height: height - 1): up -> left + up

paths(width: 9, height: 7): r |> std/io:print.ln("{{ r:d }}")
KORU
check_memo 11440 yes
sed 's/else -> 1/else |> std\/io:print.ln("visit"): _ -> 1/;s/width: 9, height: 7/width: 3, height: 2/' input.k >effect.k
mv effect.k input.k
check_memo 10 no
test "$(grep -c '^visit$' actual)" = 9

# Preserve the flat continuation stack even in optimized builds.
cp "$root/../270_010_peel_control_tak/input.k" input.k
check_memo 2 yes
grep -q __koru_seg_eval output_emitted.zig

# Compare independent calls (including cache collisions) with the flat
# machine. A deeper input must abandon the bounded attempt and use it.
cat >>output_emitted.zig <<'ZIG'
test "bounded memo defers to flat recursion" {
    const T = main_module.tak_event;
    const testing = @import("std").testing;
    try testing.expectEqual(@as(i64, 9), T.handler(&.{ .x = 32, .y = 16, .z = 8 }));
    try testing.expectEqual(@as(usize, 0), __koru_cstk.len);
    try testing.expectEqual(@as(i64, 1), T.handler(&.{ .x = 132, .y = 1, .z = 0 }));
    try testing.expect(__koru_cstk.len != 0);
    for (0..12) |i| for (0..12) |j| for (0..12) |k| {
        const x = @as(i64, @intCast(i)) - 3;
        const y = @as(i64, @intCast(j)) - 3;
        const z = @as(i64, @intCast(k)) - 3;
        __koru_cstk[0] = @intFromPtr(&T.__koru_seg_done);
        const want: i64 = @bitCast(T.__koru_seg_eval(__koru_cstk[T.__koru_lane_w..].ptr, @bitCast(x), @bitCast(y), @bitCast(z)));
        try testing.expectEqual(want, T.handler(&.{ .x = x, .y = y, .z = z }));
    };
}
ZIG
zig test output_emitted.zig -O ReleaseFast -lc --test-filter 'bounded memo'

# Renaming the event preserves eligibility. A sibling that repeats one
# input instead of permuting all of them falls outside the proof.
sed 's/tak(/walk(/g; s/tor tak /tor walk /; s/^tak =/walk =/' "$root/../270_010_peel_control_tak/input.k" >input.k
check_memo 2 yes
sed 's/x: z - 1, y: x, z: y/x: z - 1, y: x, z: x/' input.k >duplicate.k
mv duplicate.k input.k
check_memo 3 no
