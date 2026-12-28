#!/bin/bash
# Pin (CONTROL): ackermann-shaped recursion must NOT be unrolled. The pass
# refuses (no param decreases on all 3 self-call sites), so the emitted
# shape stays the flat segment machine: __koru_seg_eval present and exactly
# 1 `ack_event.handler(` site — the external call; the impl carries zero
# direct self-calls under segment lowering. If the pass fired, inline_body
# would bypass segment lowering and the census/guards would change.
set -e
if ! grep -q '__koru_seg_eval' output_emitted.zig; then
    echo "FAIL: __koru_seg_eval absent — ackermann did not keep the segment-machine lowering (pass may have transformed it)"
    exit 1
fi
sites=$(grep -o 'ack_event\.handler(' output_emitted.zig | wc -l | tr -d ' ')
if [ "$sites" -ne 1 ]; then
    echo "FAIL: expected baseline 1 ack_event.handler( site under segment lowering, found $sites — ackermann was transformed"
    exit 1
fi
if grep -qE 'm - 1\)?.*== 0|n - 1\)?.*== 0|\(m - 1\) == 0|\(n - 1\) == 0' output_emitted.zig; then
    echo "FAIL: parameter-substituted guard present — ackermann was unrolled"
    exit 1
fi
# A lone tail resumption has no freshly saved return target to specialize.
if grep -qF '@call(.always_inline, __koru_seg_eval,' output_emitted.zig; then
    echo "FAIL: inlined eval in a tail-only resumption"
    exit 1
fi

# Exactly one resumption plus the handler sentinel. Keep the direct tail
# jump and reject an indirect fallback. 270_010 needs that fallback.
if ! grep -qF '@call(.always_tail, __koru_seg_k0,' output_emitted.zig ||
   grep -qF '@as(__koru_seg_ty, @ptrFromInt(' output_emitted.zig; then
    echo "FAIL: expected direct delivery for a single resumption"
    exit 1
fi

probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
cp output_emitted.zig "$probe/check.zig"
cat >> "$probe/check.zig" <<'ZIG'

test "sentinel exits and repeated resumptions agree with the closed forms" {
    for (0..4) |m| for (0..11) |i| {
        const n: i64 = @intCast(i);
        const expected: i64 = switch (m) {
            0 => n + 1,
            1 => n + 2,
            2 => 2 * n + 3,
            3 => (@as(i64, 1) << @intCast(n + 3)) - 3,
            else => unreachable,
        };
        const got = main_module.ack_event.handler(&.{ .m = @intCast(m), .n = n });
        try @import("std").testing.expectEqual(expected, got);
    };
}
ZIG
zig test "$probe/check.zig" -lc

# Release specialization belongs inside eval: each resumed call must
# get the shortcut, while all other ranks still use the segment machine.
root=$PWD
cp "${KORU_INPUT:-input.k}" "$probe/original.k"
cd "$probe"
check_rank() {
    "${KORUC:-koruc}" input.k --release=fast -o backend.zig
    KORU_COLLAPSE_OFF=1 "$root/backend" baseline
    ./baseline >expected
    "$root/backend" candidate
    ./candidate >actual
    cmp expected actual
    grep -q '__koru_seg_eval' output_emitted.zig
    if grep -q '== 1 and .* >= 0 and .* <=' output_emitted.zig; then
        test "$1" = yes
    else
        test "$1" = no
    fi
}
cp original.k input.k
check_rank yes
grep -q 'n <= 9223372036854775805' output_emitted.zig
sed -n '/^test "sentinel exits/,$p' check.zig >>output_emitted.zig
zig test output_emitted.zig -lc -O ReleaseFast --test-filter 'sentinel exits'

# Different names, seed 3, increment 2. F(1,n) = 5 + 2*n.
sed -e 's/ack(/grow(/g' -e 's/tor ack /tor grow /' -e 's/^ack =/grow =/' \
    -e 's/n + 1/n + 2/' -e 's/n: 1)/n: 3)/' -e 's/m: 2, n: 3/m: 1, n: 9/' original.k >input.k
check_rank yes
test "$(cat actual)" = 23
grep -q 'n <= 4611686018427387901' output_emitted.zig
# Changing the forwarded argument changes the recurrence.
sed 's/n: inner)/n: inner + 1)/' original.k >input.k
check_rank no
