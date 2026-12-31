// Eased-interpolation census, slot-corrected: prop 69 (interpolatorId)
// resolves against the per-artboard object SLOT (artboards restart slot
// numbering — verified on zombie_skins: interpolator slot 2961 lives at
// array index 2970). Per file: Node.x KeyFrameDouble combos
// (prop, itype, interpolator type) plus a histogram of interpolator
// objects actually referenced by Node.x tracks.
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

const SlotKey = struct { seg: u32, slot: u64 };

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

        // Segment id per object index: increments at each Artboard.
        var seg_of = try alloc.alloc(u32, objects.len);
        var seg: u32 = 0;
        for (objects, 0..) |o, i| {
            if (o.type_name) |tn| {
                if (std.mem.eql(u8, tn, "Artboard")) seg += 1;
            }
            seg_of[i] = seg;
        }
        var slot_type = std.AutoHashMap(SlotKey, []const u8).init(alloc);
        for (objects, 0..) |o, i| {
            const tn = o.type_name orelse continue;
            if (o.slot >= 0) {
                slot_type.put(.{ .seg = seg_of[i], .slot = @intCast(o.slot) }, tn) catch {};
            }
        }

        var cur_target: ?[]const u8 = null;
        var cur_seg: u32 = 0;
        var cur_prop: u64 = 0;
        var have_prop = false;
        var combos = std.StringHashMap(void).init(alloc);
        var interps = std.StringHashMap(u64).init(alloc);

        for (objects, 0..) |o, i| {
            const tn = o.type_name orelse continue;
            const sg = seg_of[i];
            if (std.mem.eql(u8, tn, "KeyedObject")) {
                cur_seg = sg;
                if (uprop(o, 51)) |id| {
                    cur_target = slot_type.get(.{ .seg = sg, .slot = id });
                } else cur_target = "?";
                have_prop = false;
            } else if (std.mem.eql(u8, tn, "KeyedProperty")) {
                cur_prop = uprop(o, 53) orelse 0;
                have_prop = true;
            } else if (std.mem.startsWith(u8, tn, "KeyFrame")) {
                if (cur_target != null and have_prop and
                    std.mem.eql(u8, cur_target.?, "Node") and
                    cur_prop >= 13 and cur_prop <= 18)
                {
                    const it = uprop(o, 68) orelse 0;
                    const iid = uprop(o, 69);
                    const iid_t = if (iid) |id|
                        (slot_type.get(.{ .seg = cur_seg, .slot = id }) orelse "?")
                    else
                        "-";
                    var key_buf: [192]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buf, "{d}|{s}|{d}|{s}", .{
                        cur_prop, tn, it, iid_t,
                    }) catch unreachable;
                    const gop = try combos.getOrPut(alloc.dupe(u8, key) catch unreachable);
                    if (!gop.found_existing) gop.value_ptr.* = {};
                    if (iid != null and iid_t.len > 1 and !std.mem.eql(u8, iid_t, "-")) {
                        const ig = try interps.getOrPut(alloc.dupe(u8, iid_t) catch unreachable);
                        if (!ig.found_existing) ig.value_ptr.* = 0;
                        ig.value_ptr.* += 1;
                    }
                }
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
