#!/bin/bash
# Pin (CONTROL): tak-shaped recursion must NOT be unrolled — no param
# decreases on every self-call site (args permute across positions and the
# dependent call has none). The emitted shape stays the flat segment
# machine: __koru_seg_eval present and exactly 1 `tak_event.handler(` site
# — the external call. If the pass fired, inline_body would bypass segment
# lowering and the census would change.
set -e
if ! grep -q '__koru_seg_eval' output_emitted.zig; then
    echo "FAIL: __koru_seg_eval absent — tak did not keep the segment-machine lowering (pass may have transformed it)"
    exit 1
fi
sites=$(grep -o 'tak_event\.handler(' output_emitted.zig | wc -l | tr -d ' ')
if [ "$sites" -ne 1 ]; then
    echo "FAIL: expected baseline 1 tak_event.handler( site under segment lowering, found $sites — tak was transformed"
    exit 1
fi

# Only the resumption edges may inline eval. Its own recursive edge must
# stay a tail jump, including when copied into a resumption.
if [ "$(grep -c '@call(.always_inline, __koru_seg_eval,' output_emitted.zig)" -lt 3 ] ||
   [ "$(grep -c '@call(.always_tail, __koru_seg_eval,' output_emitted.zig)" != 1 ]; then
    echo "FAIL: expected at least three inlined resumptions and one tail-recursive eval edge"
    exit 1
fi
# The first descent can return directly to its own resumption. Other
# suspended calls and the bottom sentinel still need dynamic delivery.
if ! grep -qF '@call(.always_tail, __koru_seg_k0,' output_emitted.zig ||
   ! grep -qF '@call(.always_tail, @as(__koru_seg_ty, @ptrFromInt(' output_emitted.zig; then
    echo "FAIL: expected direct reentry and a dynamic return fallback"
    exit 1
fi
probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
cp output_emitted.zig "$probe/check.zig"
cat > "$probe/tests.zig" <<'ZIG'

fn referenceTak(x: i64, y: i64, z: i64) i64 {
    if (x <= y) return z;
    return referenceTak(referenceTak(x - 1, y, z), referenceTak(y - 1, z, x), referenceTak(z - 1, x, y));
}
test "flat resumptions preserve argument order and results" {
    for (0..8) |i| for (0..8) |j| for (0..8) |k| {
        const x = @as(i64, @intCast(i)) - 4;
        const y = @as(i64, @intCast(j)) - 4;
        const z = @as(i64, @intCast(k)) - 4;
        const got = main_module.tak_event.handler(&.{ .x = x, .y = y, .z = z });
        try @import("std").testing.expectEqual(referenceTak(x, y, z), got);
    };
}
test "two immediate children leave the consumed lane untouched" {
    const T = main_module.tak_event;
    const w = T.__koru_lane_w;
    var stack = [_]u64{0} ** (2 * w);
    stack[0] = @intFromPtr(&T.__koru_seg_done);
    stack[w..][0..5].* = .{ 99, 3, 2, 1, 77 };
    const before = stack;
    // Resume after tak(2,2,1). The next two children return 3 and 2,
    // then tak(1,3,2) delivers 2 to the sentinel.
    const result = T.__koru_seg_k0(stack[w..].ptr, 1, 0, 0);
    try @import("std").testing.expectEqual(@as(u64, 2), result);
    try @import("std").testing.expectEqualSlices(u64, &before, &stack);
}
ZIG
cat "$probe/tests.zig" >> "$probe/check.zig"
zig test "$probe/check.zig" -lc

# The same recursion with only the decreasing call marked can fork.
# Marking the permuted siblings too makes the entire group synchronous.
# Both cases must use the same eligibility decision as ordinary calls.
root=$PWD
source_file="$root/${KORU_INPUT:-input.k}"
cd "$probe"
sed 's/|> tak(x: \([xyz]\) - 1/|> [parallel]tak(x: \1 - 1/g' "$source_file" >input.k
test "$(grep -oF '[parallel]tak(' input.k | wc -l)" -eq 3
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
grep -qF '__koru_seg_eval' output_emitted.zig || { echo "synchronous fallback lost flat recursion"; exit 1; }
cat tests.zig >>output_emitted.zig
zig test output_emitted.zig -lc

# Shift the input to the spawn threshold while preserving the tree.
sed -e 's/|> tak(x: x - 1/|> [parallel]tak(x: x - 1/' -e 's/x: 3, y: 2, z: 1/x: 28, y: 27, z: 26/' "$source_file" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
grep -qF '.spawnWg(' output_emitted.zig || { echo "lost forkable self-call"; exit 1; }
test "$(./output)" = 27
