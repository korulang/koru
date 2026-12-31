// Animation-meta census: per file, value histograms of timing/loop props
// on animation objects (LinearAnimation, NestedSimpleAnimation,
// NestedLinearAnimation, NestedRemapAnimation, BlendAnimation*).
const std = @import("std");
const rive = @import("rive");

fn isAnim(tn: []const u8) bool {
    return std.mem.eql(u8, tn, "LinearAnimation") or
        std.mem.eql(u8, tn, "NestedSimpleAnimation") or
        std.mem.eql(u8, tn, "NestedLinearAnimation") or
        std.mem.eql(u8, tn, "NestedRemapAnimation") or
        std.mem.startsWith(u8, tn, "BlendAnimation");
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const args = try std.process.argsAlloc(alloc);
    var buf: [1 << 16]u8 = undefined;
    var file = std.fs.File.stdout();
    var fw = file.writer(&buf);
    const w = &fw.interface;

    for (args[1..]) |path| {
        const bytes = std.fs.cwd().readFileAlloc(alloc, path, 256 << 20) catch {
            try w.print("{{\"f\":{f},\"err\":\"read\"}}\n", .{std.json.fmt(path, .{})});
            continue;
        };
        const dec = rive.decode(alloc, bytes) orelse {
            try w.print("{{\"f\":{f},\"err\":\"decode\"}}\n", .{std.json.fmt(path, .{})});
            continue;
        };
        // hist: "TypeName|propKey|value" -> count
        var hist = std.StringHashMap(u64).init(alloc);
        for (dec.objects) |o| {
            const tn = o.type_name orelse continue;
            if (!isAnim(tn)) continue;
            for (o.props) |pr| {
                switch (pr.key) {
                    55, 56, 57, 58, 59, 60, 61, 62, 376 => {},
                    else => continue,
                }
                const v = switch (pr.value) {
                    .uint => |x| x,
                    .dbl => |x| if (std.math.isFinite(x) and x >= 0 and x <= 1.8e19) @as(u64, @intFromFloat(x)) else continue,
                    .boolean => |x| if (x) @as(u64, 1) else 0,
                    else => continue,
                };
                var kb: [96]u8 = undefined;
                const key = std.fmt.bufPrint(&kb, "{s}|{d}|{d}", .{ tn, pr.key, v }) catch unreachable;
                const gop = try hist.getOrPut(alloc.dupe(u8, key) catch unreachable);
                if (!gop.found_existing) gop.value_ptr.* = 0;
                gop.value_ptr.* += 1;
            }
        }
        var keys = std.ArrayList([]const u8).empty;
        defer keys.deinit(alloc);
        var it = hist.keyIterator();
        while (it.next()) |k| try keys.append(alloc, k.*);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        try w.print("{{\"f\":{f},\"h\":{{", .{std.json.fmt(path, .{})});
        for (keys.items, 0..) |k, j| {
            if (j > 0) try w.writeByte(',');
            try w.print("{f}:{d}", .{ std.json.fmt(k, .{}), hist.get(k).? });
        }
        try w.writeAll("}}\n");
        w.flush() catch {};
    }
}
