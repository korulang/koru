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

# Exercise both allocation states through the same borrow signatures.
# The Koru source intentionally omits both frees.
cd "$tmp"
unset KORU_LEAK_REPORT
cat >input.k <<'KORU'
import std/io
import std/mem

std/mem:alloc(size: 8)
| ok b
    |> std/mem:write(block: b, index: 0, value: 42)
    |> std/mem:read(block: b, index: 0): v
    |> std/mem:len(block: b): n
    |> std/io:print.ln("{{ n:d }} {{ v:d }}")
| err e |> std/io:print.ln("{{ e:s }}")

std/mem:alloc.cached(size: 16)
| ok c
    |> std/mem:write(block: c, index: 0, value: 77)
    |> std/mem:read(block: c, index: 0): w
    |> std/mem:len(block: c): m
    |> std/io:print.ln("{{ m:d }} {{ w:d }}")
| err e |> std/io:print.ln("{{ e:s }}")
KORU
koruc input.k
printf '8 42\n16 77\n' > expected
./a.out > actual
diff -u expected actual
test "$(grep -c 'koru_mem.free_event.handler(' output_emitted.zig)" = 1
test "$(grep -c 'koru_mem.free_cached_event.handler(' output_emitted.zig)" = 1
cp output_emitted.zig both.zig
zig build-obj -O ReleaseFast -target wasm32-freestanding both.zig -fno-emit-bin

# A shared borrow must leave the original state intact in either direction.
cp input.k both.k
for pair in 'b free.cached' 'c free'; do
    read -r block release <<< "$pair"
    sed "/len(block: $block)/a\\
    |> std/mem:$release(block: $block)
" both.k > input.k
    if koruc input.k > wrong.log 2>&1; then
        echo "accepted $release on $block"
        exit 1
    fi
    grep -F 'error[KORU030]: Phantom state mismatch' wrong.log
    grep -F "std/mem:$release(block: $block)" wrong.log
done

case "$(uname -s)-$(uname -m)" in
    Darwin-arm64|Darwin-x86_64|Linux-x86_64|Linux-aarch64) ;;
    *) exit 0 ;;
esac
cat >> both.zig <<'ZIG'

test "automatic cleanup caches only cached blocks and reuse zeroes the payload" {
    const expect = @import("std").testing.expect;
    const mem = koru_std.koru_mem;
    const alignment = @import("std").mem.Alignment.of(mem.Header);
    const prefix = mem.Header.offset(alignment);
    const ordinary = __koru_cache.binFor(prefix + 8, alignment).?;
    const cached = __koru_cache.binFor(prefix + 16, alignment).?;
    const before = ordinary.count;
    main();
    try expect(ordinary.count == before);
    const address = @intFromPtr(cached.head.?);
    const block = mem.alloc_cached_event.handler(&.{ .size = 16 }).ok;
    defer mem.free_cached_event.handler(&.{ .block = block });
    try expect(@intFromPtr(block) == address);
    for (mem.Header.from(block).bytes()) |byte| try expect(byte == 0);
}

test "small cache is bounded, per-thread, and only for ordinary malloc blocks" {
    const z = @import("std");
    const expect = z.testing.expect;
    const a = koru_cached_allocator();
    const T = [3]usize;
    const Worker = struct {
        fn run(p: *T) void {
            koru_cached_allocator().destroy(p);
            const reused = koru_cached_allocator().create(T) catch unreachable;
            if (@intFromPtr(reused) != @intFromPtr(p)) @panic("missed cross-thread reuse");
            koru_cached_allocator().destroy(reused);
        }
    };
    try expect(__koru_cache.enabled);
    try expect(__koru_cache.binFor(17, .of(usize)) == null);
    try expect(__koru_cache.binFor(72, .of(usize)) == null);
    try expect(__koru_cache.binFor(16, .fromByteUnits(4096)) == null);
    const bin = __koru_cache.binFor(@sizeOf(T), .of(T)).?;
    var slots: [2049]*T = undefined;
    for (&slots) |*slot| slot.* = try a.create(T);
    for (slots) |slot| a.destroy(slot);
    try expect(bin.count == slots.len);
    const p = try a.create(T);
    try expect(bin.count == slots.len - 1);
    const worker = try z.Thread.spawn(.{}, Worker.run, .{p});
    worker.join();
    try expect(bin.count == slots.len - 1);
    var bytes = try a.alloc(u8, 24);
    bytes[0] = 93;
    bytes = try a.realloc(bytes, 4096);
    try expect(bytes[0] == 93);
    a.free(bytes);
}

threadlocal var probe_grows: usize = 0;

test "one busy size borrows spare capacity and yields it to other sizes" {
    const z = @import("std");
    const Worker = struct {
        fn run() !void {
            const expect = z.testing.expect;
            const a = koru_cached_allocator();
            const Small = [2]usize;
            const Large = [8]usize;
            const small = __koru_cache.binFor(@sizeOf(Small), .of(Small)).?;
            const large = __koru_cache.binFor(@sizeOf(Large), .of(Large)).?;
            const capacity = 576 * 1024 / @sizeOf(Small);
            const slots = try z.testing.allocator.alloc(*Small, capacity + 1);
            defer z.testing.allocator.free(slots);
            for (slots) |*slot| slot.* = try a.create(Small);
            for (slots) |slot| a.destroy(slot);
            try expect(small.count == capacity);
            // One successful growth. The overflow block cannot fit even in an otherwise empty cache.
            try z.testing.expectEqual(@as(usize, 1), probe_grows);

            // Pressure from a new class must reclaim borrowed space.
            var other: [2049]*Large = undefined;
            for (&other) |*slot| slot.* = try a.create(Large);
            for (other) |slot| a.destroy(slot);
            try expect(large.count == 2048);
            try expect(small.count == capacity - 4 * large.count);
            const p = try a.create(Large);
            try expect(large.count == 2047);
            a.destroy(p);
            try expect(large.count == 2048);
        }
        fn checked() void {
            run() catch @panic("cache pressure check failed");
        }
    };
    const worker = try z.Thread.spawn(.{}, Worker.checked, .{});
    worker.join();
}
ZIG
sed 's/var spare: usize = budget;/probe_grows += 1; var spare: usize = budget;/' both.zig > pressure.zig
zig test -O ReleaseFast -lc pressure.zig
