// Track census: per file, the set of animated (target type, property key,
// keyframe type, interpolation type, interpolator type) combinations plus
// interpolator object histogram. objectId/interpolatorId resolve against
// the object array (index == id, verified on emptybind).
const std = @import("std");
const rive = @import("rive");

fn uprop(o: rive.RivObj, key: u16) ?u64 {
    for (o.props) |pr| {
        if (pr.key == key) {
            return switch (pr.value) {
                .uint => |x| x,
                else => null,
            };
        }
    }
    return null;
}

fn typeAt(objects: []const rive.RivObj, id: u64) []const u8 {
    if (id >= objects.len) return "?";
    return objects[@intCast(id)].type_name orelse "?";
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
        const bytes = std.fs.cwd().readFileAlloc(alloc, path, 256 << 20) catch |e| {
            try w.print("{{\"f\":{f},\"err\":\"read {s}\"}}\n", .{ std.json.fmt(path, .{}), @errorName(e) });
            continue;
        };
        const dec = rive.decode(alloc, bytes) orelse {
            try w.print("{{\"f\":{f},\"err\":\"decode\"}}\n", .{std.json.fmt(path, .{})});
            continue;
        };
        const objects = dec.objects;

        var combos = std.StringHashMap(void).init(alloc);
        var interps = std.StringHashMap(u64).init(alloc);
        var cur_obj: ?[]const u8 = null;
        var cur_prop: u64 = 0;
        var have_prop = false;

        for (objects) |o| {
            const tn = o.type_name orelse continue;
            if (std.mem.eql(u8, tn, "KeyedObject")) {
                if (uprop(o, 51)) |id| cur_obj = typeAt(objects, id) else cur_obj = "?";
                have_prop = false;
            } else if (std.mem.eql(u8, tn, "KeyedProperty")) {
                cur_prop = uprop(o, 53) orelse 0;
                have_prop = true;
            } else if (std.mem.startsWith(u8, tn, "KeyFrame")) {
                if (cur_obj != null and have_prop) {
                    const it = uprop(o, 68) orelse 0;
                    const iid = uprop(o, 69);
                    const iid_t = if (iid) |id| typeAt(objects, id) else "-";
                    var key_buf: [192]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buf, "{s}|{d}|{s}|{d}|{s}", .{
                        cur_obj.?, cur_prop, tn, it, iid_t,
                    }) catch unreachable;
                    const gop = try combos.getOrPut(alloc.dupe(u8, key) catch unreachable);
                    if (!gop.found_existing) gop.value_ptr.* = {};
                }
            } else if (std.mem.endsWith(u8, tn, "Interpolator")) {
                const gop = try interps.getOrPut(tn);
                if (!gop.found_existing) gop.value_ptr.* = 0;
                gop.value_ptr.* += 1;
            }
        }

        var keys = std.ArrayList([]const u8).empty;
        defer keys.deinit(alloc);
        var it = combos.keyIterator();
        while (it.next()) |k| try keys.append(alloc, k.*);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);

        try w.print("{{\"f\":{f},\"c\":[", .{std.json.fmt(path, .{})});
        for (keys.items, 0..) |k, j| {
            if (j > 0) try w.writeByte(',');
            try w.print("{f}", .{std.json.fmt(k, .{})});
        }
        try w.writeAll("],\"i\":{");
        var first = true;
        var iit = interps.iterator();
        while (iit.next()) |e| {
            if (!first) try w.writeByte(',');
            first = false;
            try w.print("{f}:{d}", .{ std.json.fmt(e.key_ptr.*, .{}), e.value_ptr.* });
        }
        try w.writeAll("}}\n");
        w.flush() catch {};
    }
}
