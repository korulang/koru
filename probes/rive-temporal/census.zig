// Batch .riv census: one JSONL record per file.
//   {"f":path,"err":msg} on decode failure, else
//   {"f":path,"hist":{type:count},"det":[{i,t,parent,slot,props:{key:val}}]}
// det covers state-machine graph objects only; hist covers every object.
const std = @import("std");
const rive = @import("rive");

fn watch(tn: ?[:0]const u8) bool {
    const names = [_][]const u8{
        "Artboard", "StateMachine", "StateMachineLayer", "EntryState",
        "AnyState", "ExitState", "AnimationState", "NestedStateMachine",
        "NestedAnimation", "NestedSimpleAnimation", "NestedLinearAnimation",
        "NestedRemapAnimation", "NestedArtboard", "StateTransition",
        "LinearAnimation", "NestedInput", "NestedBool", "NestedNumber",
        "NestedTrigger", "BlendState1D", "BlendState1DInput", "BlendAnimation",
        "BlendStateTransition", "BlendAnimationDirect", "StateMachineListener",
        "ListenerInputChange", "TransitionInputCondition",
        "TransitionViewModelCondition", "BindablePropertyBoolean",
        "BindablePropertyTrigger", "BindablePropertyNumber",
        "BindablePropertyString", "BindablePropertyColor",
        "BindablePropertyEnum", "BindablePropertyId", "DataBindContext",
        "TransitionPropertyViewModelComparator", "ListenerViewModelChange",
        "ViewModel", "ViewModelPropertyTrigger", "ViewModelPropertyBoolean",
        "ViewModelPropertyNumber", "ViewModelInstance", "ArtboardProperty",
        "KeyFrameCallback", "ListenerAnimation",
    };
    const name = tn orelse return false;
    for (names) |w| if (std.mem.eql(u8, name, w)) return true;
    return false;
}

fn writeProp(w: *std.Io.Writer, pr: rive.Prop) !void {
    try w.print("\"{d}\":", .{pr.key});
    switch (pr.value) {
        .uint => |x| try w.print("{d}", .{x}),
        .dbl => |x| try w.print("{d}", .{x}),
        .color => |x| try w.print("{d}", .{x}),
        .boolean => |x| try w.print("{}", .{x}),
        .bytes => |b| {
            if (b.len <= 200 and std.unicode.utf8ValidateSlice(b)) {
                try w.print("{f}", .{std.json.fmt(b, .{})});
            } else {
                try w.print("{{\"bytes\":{d}}}", .{b.len});
            }
        },
    }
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
        var hist = std.StringHashMap(u64).init(alloc);
        for (dec.objects) |o| {
            const tn = o.type_name orelse "?";
            const gop = try hist.getOrPut(tn);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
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
        try w.print("{{\"f\":{f},\"hist\":{{", .{std.json.fmt(path, .{})});
        for (keys.items, 0..) |k, j| {
            if (j > 0) try w.writeByte(',');
            try w.print("{f}:{d}", .{ std.json.fmt(k, .{}), hist.get(k).? });
        }
        try w.writeAll("},\"det\":[");
        var first = true;
        for (dec.objects, 0..) |o, i| {
            if (!watch(o.type_name)) continue;
            if (!first) try w.writeByte(',');
            first = false;
            const tn = o.type_name orelse "?";
            try w.print("{{\"i\":{d},\"t\":{f},\"p\":{d},\"s\":{d},\"props\":{{", .{ i, std.json.fmt(tn, .{}), o.parent_obj, o.slot });
            for (o.props, 0..) |pr, j| {
                if (j > 0) try w.writeByte(',');
                try writeProp(w, pr);
            }
            try w.writeAll("}}");
        }
        try w.writeAll("]}\n");
        w.flush() catch {};
    }
}
