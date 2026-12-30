// Read-only projection for glance. Each call to collect owns exactly one
// module's declarations, including its merged parts. All storage is arena-lived.
const std = @import("std");
const ast = @import("ast");
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Fields = std.StringHashMapUnmanaged(Text);

const Face = struct {
    glyph: ?Text = null,
    accent: ?Text = null,
    image: ?Text = null,

    fn over(self: Face, base: Face) Face {
        return .{
            .glyph = self.glyph orelse base.glyph,
            .accent = self.accent orelse base.accent,
            .image = self.image orelse base.image,
        };
    }

    pub fn prefix(self: Face) void {
        if (self.glyph) |g| std.debug.print("{s} ", .{g});
    }

    pub fn details(self: Face) void {
        if (self.accent) |c| std.debug.print("  {s}", .{c});
        if (self.image) |path| std.debug.print("  {s}", .{path});
    }
};

const Decoration = struct {
    face: Face = .{},
    branches: Fields = .{},
};

pub const Scope = struct {
    module: Face = .{},
    module_declared: bool = false,
    tors: std.AutoHashMapUnmanaged(*const ast.EventDecl, Decoration) = .empty,

    pub fn prefix(self: Scope, ed: *const ast.EventDecl) void {
        const own = self.tors.get(ed) orelse Decoration{};
        own.face.over(self.module).prefix();
    }

    pub fn printBranches(self: Scope, alloc: Allocator, ed: *const ast.EventDecl) void {
        const own = self.tors.get(ed) orelse if (self.module_declared) Decoration{} else return;
        for (ed.branches) |branch| {
            const mark = if (branch.kind == .effect) "!" else "|";
            std.debug.print("    {s} ", .{mark});
            if (own.branches.get(branch.name)) |glyph| std.debug.print("{s} ", .{glyph});
            if (branch.is_panic) std.debug.print("?!", .{}) else if (branch.is_optional) std.debug.print("?", .{});
            std.debug.print("{s}", .{branch.name});
            if (branch.resume_type) |rt| std.debug.print(" -> {s}", .{rt});
            std.debug.print("\n", .{});
            for (branch.resume_arms orelse &.{}) |arm| {
                const key = std.fmt.allocPrint(alloc, "{s}.{s}", .{ branch.name, arm.name }) catch @panic("out of memory");
                std.debug.print("      | ", .{});
                if (own.branches.get(key)) |glyph| std.debug.print("{s} ", .{glyph});
                std.debug.print("{s}\n", .{arm.name});
            }
        }
    }

    pub fn details(self: Scope, ed: *const ast.EventDecl) void {
        if (self.tors.get(ed)) |own| own.face.details();
    }
};

fn safe(value: Text) bool {
    if (value.len == 0) return false;
    for (value) |c| if (c < 32 or c == 127) return false;
    return true;
}

fn color(value: Text) bool {
    if (value.len != 7 or value[0] != '#') return false;
    for (value[1..]) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

fn parse(alloc: Allocator, body: Text, module: bool) !Decoration {
    const json = try std.mem.concat(alloc, u8, &.{ "{", body, "}" });
    const fields = try std.json.parseFromSliceLeaky(std.json.Value, alloc, json, .{});
    var result = Decoration{};
    var it = fields.object.iterator();
    while (it.next()) |field| {
        const key = field.key_ptr.*;
        const v = field.value_ptr.*;
        if (!safe(key) or v != .string or !safe(v.string)) return error.ExpectedPrintableString;
        if (std.mem.eql(u8, key, "glyph")) {
            result.face.glyph = v.string;
        } else if (std.mem.eql(u8, key, "accent")) {
            if (!color(v.string)) return error.ExpectedHexColor;
            result.face.accent = v.string;
        } else if (std.mem.eql(u8, key, "image")) {
            result.face.image = v.string;
        } else if (module) {
            return error.UnknownModuleField;
        } else {
            const branch = if (std.mem.startsWith(u8, key, "branch.")) key["branch.".len..] else key;
            if (result.branches.contains(branch)) return error.DuplicateBranch;
            try result.branches.put(alloc, branch, v.string);
        }
    }
    return result;
}

// Repository artwork is optional. Never open an image or interpret a path
// supplied by the manifest. Stop at the owner's checkout boundary.
fn repository(alloc: Allocator, file: Text) Face {
    const path = std.fs.cwd().realpathAlloc(alloc, file) catch return .{};
    var dir = std.fs.path.dirname(path) orelse return .{};
    while (true) {
        var root = std.fs.openDirAbsolute(dir, .{}) catch return .{};
        defer root.close();
        if (root.readFileAlloc(alloc, "visual-identity.json", 65536)) |raw| {
            const Manifest = struct {
                glyph: ?Text = null,
                palette: struct { accent: ?Text = null } = .{},
                avatar: ?struct { mark: ?Text = null } = null,
            };
            const m = std.json.parseFromSliceLeaky(Manifest, alloc, raw, .{ .ignore_unknown_fields = true }) catch return .{};
            var face = Face{};
            if (m.glyph) |g| face.glyph = if (safe(g)) g else null;
            if (m.palette.accent) |c| face.accent = if (color(c)) c else null;
            if (m.avatar) |a| {
                if (a.mark) |mark| face.image = if (safe(mark)) mark else null;
            }
            return face;
        } else |_| {}
        if (root.access(".git", .{})) |_| return .{} else |_| {}
        const parent = std.fs.path.dirname(dir) orelse return .{};
        if (parent.len >= dir.len) return .{};
        dir = parent;
    }
}

fn fail(flow: *const ast.Flow, reason: Text, name: Text) noreturn {
    std.debug.print("{s}:{d}: std/visual: {s} '{s}'\n", .{ flow.location.file, flow.location.line, reason, name });
    std.process.exit(1);
}

fn hasBranch(ed: *const ast.EventDecl, key: Text) bool {
    for (ed.branches) |b| {
        if (std.mem.eql(u8, key, b.name)) return true;
        if (key.len <= b.name.len or key[b.name.len] != '.' or !std.mem.startsWith(u8, key, b.name)) continue;
        for (b.resume_arms orelse &.{}) |arm| {
            if (std.mem.eql(u8, key[b.name.len + 1..], arm.name)) return true;
        }
    }
    return false;
}

pub fn collect(alloc: Allocator, items: []const ast.Item) !Scope {
    var scope = Scope{};
    var targets: ?std.StringHashMapUnmanaged(*const ast.EventDecl) = null;
    for (items) |*item| {
        if (item.* != .flow) continue;
        const flow = &item.flow;
        const inv = flow.inv();
        const q = inv.path.module_qualifier orelse continue;
        if (!std.mem.eql(u8, q, "std.visual") or inv.path.segments.len != 1) continue;
        const name = inv.path.segments[0];
        const module = std.mem.eql(u8, name, "module");
        if (!module and !std.mem.eql(u8, name, "default")) continue;
        if (targets == null) {
            scope.module = repository(alloc, flow.location.file);
            targets = .empty;
            for (items) |*decl| {
                if (decl.* != .event_decl) continue;
                const key = try std.mem.join(alloc, ".", decl.event_decl.path.segments);
                try targets.?.put(alloc, key, &decl.event_decl);
            }
        }
        if (inv.args.len != @as(usize, if (module) 1 else 2)) fail(flow, "expected source block", name);
        const src = inv.args[inv.args.len - 1].source_value orelse fail(flow, "expected source block", name);
        const decor = parse(alloc, src.text, module) catch |err| fail(flow, @errorName(err), name);
        if (module) {
            if (scope.module_declared) fail(flow, "duplicate identity", name);
            scope.module_declared = true;
            scope.module = decor.face.over(scope.module);
        } else {
            const target = inv.args[0].value;
            const ed = targets.?.get(target) orelse fail(flow, "unknown tor", target);
            if (scope.tors.contains(ed)) fail(flow, "duplicate identity", target);
            var keys = decor.branches.keyIterator();
            while (keys.next()) |key| {
                if (!hasBranch(ed, key.*)) fail(flow, "unknown branch", key.*);
            }
            try scope.tors.put(alloc, ed, decor);
        }
    }
    return scope;
}

test "visual fields inherit independently and branch labels stay local" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = try parse(a, "\"glyph\":\"📁\",\"accent\":\"#123abc\"", true);
    const own = try parse(a, "\"glyph\":\"📖\",\"branch.glyph\":\"G\",\"ask.timeout\":\"T\"", false);
    const resolved = own.face.over(base.face);
    try std.testing.expectEqualStrings("📖", resolved.glyph.?);
    try std.testing.expectEqualStrings("#123abc", resolved.accent.?);
    try std.testing.expectEqualStrings("G", own.branches.get("glyph").?);
    try std.testing.expectEqualStrings("T", own.branches.get("ask.timeout").?);
    try std.testing.expectEqual(@as(usize, 0), base.branches.count());
}

test "visual source rejects invalid colors, terminal escapes and module branch fields" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.ExpectedHexColor, parse(a, "\"accent\":\"#banana\"", false));
    try std.testing.expectError(error.ExpectedPrintableString, parse(a, "\"glyph\":\"\\u001b[0m\"", false));
    try std.testing.expectError(error.UnknownModuleField, parse(a, "\"done\":\"X\"", true));
}
