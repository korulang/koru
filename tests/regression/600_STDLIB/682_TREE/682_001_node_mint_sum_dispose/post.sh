#!/bin/bash
# The sum in input.k is computed before disposal. Observe destruction
# separately, including a missing left edge and a recursive call beyond
# the inlined levels. Each node must be destroyed once in postorder.
set -eu
grep -q 'inline fn __koru_tree_step_Node' output_emitted.zig || {
    echo 'missing bounded tree disposal expansion'
    exit 1
}
# Expand the borrowed traversal only. The owning constructor stays ordinary.
test "$(grep -Fc 'return __koru_tree_step(2, &__koru_event_input);' output_emitted.zig)" = 1
test "$(grep -Fc 'sum_event.__koru_tree_child(__koru_levels,' output_emitted.zig)" = 2
test "$(grep -Fc 'build_event.handler(' output_emitted.zig)" = 3
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -e 's/if (local_cache) |cache|/probe_lookups += 1; if (local_cache) |cache|/' \
    -e 's/__koru_cache\.destroy(__koru_slot, __koru_n);/recordFree(__koru_n.item); &/' output_emitted.zig > "$tmp/walk.zig"
cat >> "$tmp/walk.zig" <<'ZIG'

threadlocal var probe_lookups: usize = 0;
var order: [7]i64 = undefined;
var count: usize = 0;
fn recordFree(item: i64) void {
    order[count] = item;
    count += 1;
}
fn node(item: i64, left: ?*main_module.Node, right: ?*main_module.Node) *main_module.Node {
    return main_module.mint_Node_event.handler(&.{ .item = item, .left = left, .right = right });
}
test "sparse owned tree disposal" {
    const testing = @import("std").testing;
    const baseline = __koru_leak_count.load(.monotonic);
    main_module.dispose_Node_event.handler(&.{ .t = null });
    try testing.expectEqual(@as(usize, 0), count);
    const deep = node(3, null, node(2, node(1, null, null), null));
    const root = node(6, deep, node(5, null, node(4, null, null)));
    try testing.expectEqual(@as(i64, 0), main_module.sum_event.handler(&.{ .t = null }));
    try testing.expectEqual(@as(i64, 27), main_module.sum_event.handler(&.{ .t = root }));
    const root_address = @intFromPtr(root);
    probe_lookups = 0;
    main_module.dispose_Node_event.handler(&.{ .t = root });
    try testing.expectEqual(@as(usize, if (__koru_cache.enabled) 1 else 0), probe_lookups);
    try testing.expectEqualSlices(i64, &.{ 1, 2, 3, 4, 5, 6 }, order[0..count]);
    if (comptime __koru_cache.enabled) {
        // The root was released last. Mint must take that exact block from
        // the node bin and initialize its child pointers before traversal.
        const Node = main_module.Node;
        const bin = __koru_cache.binFor(@sizeOf(Node), .of(Node)).?;
        try testing.expect(bin.head != null);
        try testing.expectEqual(root_address, @intFromPtr(bin.head.?));
        const reused = node(7, null, null);
        try testing.expectEqual(root_address, @intFromPtr(reused));
        try testing.expect(reused.left == null and reused.right == null);
        main_module.dispose_Node_event.handler(&.{ .t = reused });
        try testing.expectEqualSlices(i64, &.{ 1, 2, 3, 4, 5, 6, 7 }, order[0..count]);
    }
    try testing.expectEqual(baseline, __koru_leak_count.load(.monotonic));
}
test "a transferred tree uses the disposing thread cache" {
    if (comptime !__koru_cache.enabled) return;
    const z = @import("std");
    const Node = main_module.Node;
    const Worker = struct {
        fn run(root: *Node) void {
            const address = @intFromPtr(root);
            probe_lookups = 0;
            main_module.dispose_Node_event.handler(&.{ .t = root });
            if (probe_lookups != 1) @panic("expected one lookup for the walk");
            const bin = __koru_cache.binFor(@sizeOf(Node), .of(Node)).?;
            if (bin.count != 2 or @intFromPtr(bin.head.?) != address) @panic("wrong thread cache");
        }
    };
    count = 0;
    const root = node(2, null, node(1, null, null));
    const bin = __koru_cache.binFor(@sizeOf(Node), .of(Node)).?;
    const before = bin.count;
    const worker = try z.Thread.spawn(.{}, Worker.run, .{root});
    worker.join();
    try z.testing.expectEqual(before, bin.count);
    try z.testing.expectEqualSlices(i64, &.{ 1, 2 }, order[0..count]);
}
ZIG
zig test -lc "$tmp/walk.zig"
zig test -O ReleaseFast -lc "$tmp/walk.zig"
