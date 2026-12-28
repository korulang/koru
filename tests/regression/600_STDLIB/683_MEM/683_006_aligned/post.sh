#!/usr/bin/env bash
# Check the actual payload address and the allocator chosen in emitted Zig.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
cp output_emitted.zig "$tmp/mem.zig"
cat >> "$tmp/mem.zig" <<'ZIG'

test "ordinary, over-aligned and rejected block requests" {
    const testing = @import("std").testing;
    const mem = koru_std.koru_mem;
    const baseline = __koru_leak_count.load(.monotonic);
    for ([_]usize{ 1, 8, 64, 4096 }) |a| {
        const result = mem.alloc_aligned_event.handler(&.{ .size = 65, .alignment = a });
        const block = result.ok;
        defer mem.free_event.handler(&.{ .block = block });
        const data = mem.Header.from(block).bytes();
        try testing.expectEqual(@as(usize, 65), data.len);
        try testing.expect(@intFromPtr(data.ptr) % a == 0);
        for (data) |byte| try testing.expect(byte == 0);
    }
    try testing.expectEqual(baseline, __koru_leak_count.load(.monotonic));
    for ([_]usize{ 0, 3 }) |a| {
        try testing.expect(mem.alloc_aligned_event.handler(&.{ .size = 1, .alignment = a }) == .err);
    }
    try testing.expect(mem.alloc_aligned_event.handler(&.{ .size = @import("std").math.maxInt(usize), .alignment = 8 }) == .err);
    if (!__koru_leak_mode) {
        try testing.expect(__koruBacking(.of(usize)).vtable == @import("std").heap.raw_c_allocator.vtable);
        try testing.expect(__koruBacking(.fromByteUnits(4096)).vtable == @import("std").heap.c_allocator.vtable);
    }
}
test "allocator growth preserves data, alignment and allocation count" {
    const stdlib = @import("std");
    const allocator = koru_allocator();
    const before = __koru_leak_count.load(.monotonic);
    inline for (.{ 8, 4096 }) |a| {
        var bytes = try allocator.alignedAlloc(u8, .fromByteUnits(a), 16);
        defer allocator.free(bytes);
        bytes[0] = 55;
        if (allocator.resize(bytes, 32)) bytes = bytes.ptr[0..32];
        bytes = try allocator.realloc(bytes, 8192);
        try stdlib.testing.expect(@intFromPtr(bytes.ptr) % a == 0);
        try stdlib.testing.expectEqual(@as(u8, 55), bytes[0]);
    }
    try stdlib.testing.expectEqual(before, __koru_leak_count.load(.monotonic));
}
ZIG
zig test "$tmp/mem.zig" -lc
# Bounds failures must not introduce a host stderr dependency on Wasm.
zig build-obj -O ReleaseFast -target wasm32-freestanding output_emitted.zig -fno-emit-bin
