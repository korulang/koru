const std = @import("std");
const ast = @import("ast");
const errors = @import("errors");

pub const Error = error{InvalidAdmissionProjection} || std.mem.Allocator.Error;

const delivery_names = [_][]const u8{ "effect", "ordinal", "kind", "plainint" };
const reserved_names = [_][]const u8{ "capability", "argcount", "fieldrows", "kinds", "plainints", "kind", "plainint", "outcome" };

const StateField = struct {
    name: []const u8,
    type_name: []const u8,
};

fn isIntScalar(t: []const u8) bool {
    const names = [_][]const u8{ "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize" };
    for (names) |n| if (std.mem.eql(u8, t, n)) return true;
    return false;
}

fn splitTopLevel(allocator: std.mem.Allocator, text: []const u8, delimiter: u8) !std.ArrayList([]const u8) {
    var out = std.ArrayList([]const u8){ .items = &.{}, .capacity = 0 };
    var depth: usize = 0;
    var start: usize = 0;
    for (text, 0..) |c, i| {
        switch (c) {
            '{', '[', '(', '<' => depth += 1,
            '}', ']', ')', '>' => {
                if (depth > 0) depth -= 1;
            },
            else => {},
        }
        if (c == delimiter and depth == 0) {
            try out.append(allocator, std.mem.trim(u8, text[start..i], " \t\r\n"));
            start = i + 1;
        }
    }
    try out.append(allocator, std.mem.trim(u8, text[start..], " \t\r\n"));
    return out;
}

fn parseRecordType(allocator: std.mem.Allocator, text: []const u8) !?[]StateField {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len < 2 or trimmed[0] != '{' or trimmed[trimmed.len - 1] != '}') return null;
    const inner = std.mem.trim(u8, trimmed[1 .. trimmed.len - 1], " \t\r\n");
    if (inner.len == 0) return try allocator.alloc(StateField, 0);
    const parts = try splitTopLevel(allocator, inner, ',');
    var fields = try std.ArrayList(StateField).initCapacity(allocator, parts.items.len);
    for (parts.items) |part| {
        if (part.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, part, ':') orelse return null;
        const name = std.mem.trim(u8, part[0..colon], " \t\r\n");
        const ty = std.mem.trim(u8, part[colon + 1 ..], " \t\r\n");
        if (name.len == 0 or ty.len == 0) return null;
        try fields.append(allocator, .{ .name = try allocator.dupe(u8, name), .type_name = try allocator.dupe(u8, ty) });
    }
    return try fields.toOwnedSlice(allocator);
}

fn supportedType(allocator: std.mem.Allocator, text: []const u8) bool {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.eql(u8, t, "string")) return true;
    if (isIntScalar(t)) return true;
    if (t.len > 2 and t[0] == '[') {
        const close = std.mem.indexOfScalar(u8, t, ']') orelse return false;
        if (close <= 1) return false;
        for (t[1..close]) |c| if (!std.ascii.isDigit(c)) return false;
        return isIntScalar(std.mem.trim(u8, t[close + 1 ..], " \t\r\n"));
    }
    if (t.len > 0 and t[0] == '{') {
        const parsed = parseRecordType(allocator, t) catch return false;
        const fields = parsed orelse return false;
        if (fields.len == 0) return false;
        for (fields) |f| {
            if (!supportedType(allocator, f.type_name)) return false;
        }
        return true;
    }
    return false;
}

fn inputFieldIndex(fields: []const ast.Field, name: []const u8) ?usize {
    for (fields, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return i;
    return null;
}

fn samePath(a: ast.DottedPath, b: ast.DottedPath) bool {
    if ((a.module_qualifier == null) != (b.module_qualifier == null)) return false;
    if (a.module_qualifier) |am| {
        if (!std.mem.eql(u8, am, b.module_qualifier.?)) return false;
    }
    if (a.segments.len != b.segments.len) return false;
    for (a.segments, b.segments) |as, bs| if (!std.mem.eql(u8, as, bs)) return false;
    return true;
}

fn report(reporter: ?*errors.ErrorReporter, loc: errors.SourceLocation, comptime fmt: []const u8, args: anytype) void {
    if (reporter) |r| {
        r.addErrorAtLocation(.KORU216, loc, fmt, args) catch {};
    }
}

fn fail(reporter: ?*errors.ErrorReporter, loc: errors.SourceLocation, comptime fmt: []const u8, args: anytype) Error {
    report(reporter, loc, fmt, args);
    return error.InvalidAdmissionProjection;
}

fn dupeAnnotationsWithRetain(allocator: std.mem.Allocator, old: []const []const u8) ![]const []const u8 {
    for (old) |a| if (std.mem.eql(u8, a, "retain")) return old;
    const new = try allocator.alloc([]const u8, old.len + 1);
    for (old, 0..) |a, i| new[i] = a;
    new[old.len] = "retain";
    return new;
}

fn clonePathWithWrapperName(allocator: std.mem.Allocator, path: ast.DottedPath) !ast.DottedPath {
    if (path.segments.len == 0) return error.InvalidAdmissionProjection;
    const segs = try allocator.alloc([]const u8, path.segments.len);
    for (path.segments, 0..) |seg, i| {
        segs[i] = if (i + 1 == path.segments.len)
            try std.fmt.allocPrint(allocator, "{s}-stream", .{seg})
        else
            try allocator.dupe(u8, seg);
    }
    return .{
        .module_qualifier = if (path.module_qualifier) |mq| try allocator.dupe(u8, mq) else null,
        .segments = segs,
    };
}

fn buildModulePrefix(allocator: std.mem.Allocator, module_name: ?[]const u8, main_module_name: []const u8) ![]const u8 {
    const mp = module_name orelse main_module_name;
    if (mp.len == 0 or std.mem.eql(u8, mp, main_module_name) or std.mem.eql(u8, mp, "main")) return try allocator.dupe(u8, "main_module");
    var out = std.ArrayList(u8){ .items = &.{}, .capacity = 0 };
    var it = if (std.mem.indexOfScalar(u8, mp, '/') != null) std.mem.splitScalar(u8, mp, '/') else std.mem.splitScalar(u8, mp, '.');
    var first = true;
    while (it.next()) |seg| {
        if (!first) try out.append(allocator, '.');
        try out.appendSlice(allocator, "koru_");
        try out.appendSlice(allocator, seg);
        first = false;
    }
    return try out.toOwnedSlice(allocator);
}

fn eventStructName(allocator: std.mem.Allocator, path: ast.DottedPath) ![]const u8 {
    var out = std.ArrayList(u8){ .items = &.{}, .capacity = 0 };
    for (path.segments, 0..) |seg, i| {
        if (i > 0) try out.append(allocator, '_');
        for (seg) |c| try out.append(allocator, if (c == '-' or c == '.') '_' else c);
    }
    return try out.toOwnedSlice(allocator);
}

fn invocationsHitPath(node: *const ast.Node, path: ast.DottedPath) bool {
    switch (node.*) {
        .invocation => |*inv| return samePath(inv.path, path),
        .label_with_invocation => |*lwi| return samePath(lwi.invocation.path, path),
        .conditional_block => |*cb| {
            for (cb.nodes) |*child| if (invocationsHitPath(child, path)) return true;
        },
        .conditional => |*cond| {
            for (cond.branches) |*branch| if (continuationsHitPath(branch.body, path)) return true;
        },
        .foreach => |*fe| {
            for (fe.branches) |*branch| if (continuationsHitPath(branch.body, path)) return true;
        },
        .switch_result => |*sw| {
            for (sw.branches) |*branch| if (continuationsHitPath(branch.body, path)) return true;
        },
        else => {},
    }
    return false;
}

fn continuationsHitPath(conts: []const ast.Continuation, path: ast.DottedPath) bool {
    for (conts) |*cont| {
        if (cont.node) |*node| {
            if (invocationsHitPath(node, path)) return true;
        }
        if (continuationsHitPath(cont.continuations, path)) return true;
    }
    return false;
}

fn validateAndPlan(
    allocator: std.mem.Allocator,
    items: []const ast.Item,
    event: *ast.EventDecl,
    reporter: ?*errors.ErrorReporter,
) ![]StateField {
    if (!event.hasAnnotation("admission")) return error.InvalidAdmissionProjection;
    if (event.return_type == null or event.branches.len != 0) {
        return fail(reporter, event.location, "admission tor must use a bare record return (-> {{ ... }}) with no terminal union", .{});
    }

    var seen_delivery: usize = 0;
    for (delivery_names) |name| {
        const idx = inputFieldIndex(event.input.fields, name) orelse {
            return fail(reporter, event.location, "admission tor is missing delivery field '{s}': i64", .{name});
        };
        const f = event.input.fields[idx];
        if (!std.mem.eql(u8, std.mem.trim(u8, f.type, " \t\r\n"), "i64")) {
            return fail(reporter, event.location, "admission delivery field '{s}' must be i64, got {s}", .{ name, f.type });
        }
        seen_delivery += 1;
    }
    if (seen_delivery != 4) unreachable;

    var states = std.ArrayList(StateField){ .items = &.{}, .capacity = 0 };
    for (event.input.fields) |f| {
        var is_delivery = false;
        for (delivery_names) |dn| if (std.mem.eql(u8, f.name, dn)) {
            is_delivery = true;
            break;
        };
        if (is_delivery) continue;
        for (reserved_names) |rn| {
            if (std.mem.eql(u8, f.name, rn) and !std.mem.eql(u8, f.name, "plainint")) {
                return fail(reporter, event.location, "admission state field '{s}' collides with generated streaming wrapper surface", .{f.name});
            }
        }
        if (std.mem.eql(u8, f.name, "scope") and !std.mem.eql(u8, std.mem.trim(u8, f.type, " \t\r\n"), "string")) {
            return fail(reporter, event.location, "admission state field 'scope' must be string", .{});
        }
        if (f.phantom != null or f.is_source or f.is_expression or f.is_file or f.is_embed_file or f.is_invocation_meta) {
            return fail(reporter, event.location, "admission state field '{s}' uses a type lane the projection cannot transport", .{f.name});
        }
        if (!supportedType(allocator, f.type)) {
            return fail(reporter, event.location, "admission state field '{s}' has unsupported projected type {s}", .{ f.name, f.type });
        }
        try states.append(allocator, .{ .name = f.name, .type_name = std.mem.trim(u8, f.type, " \t\r\n") });
    }

    const parsed_opt = try parseRecordType(allocator, event.return_type.?);
    const outputs = parsed_opt orelse {
        return fail(reporter, event.location, "admission tor return type must be a flat record of state fields", .{});
    };
    if (outputs.len != states.items.len) {
        return fail(reporter, event.location, "admission output state count ({d}) does not match input state count ({d})", .{ outputs.len, states.items.len });
    }
    for (outputs) |out| {
        for (delivery_names) |dn| if (std.mem.eql(u8, out.name, dn)) {
            return fail(reporter, event.location, "admission output must not contain delivery field '{s}'", .{dn});
        };
        var found = false;
        for (states.items) |st| {
            if (std.mem.eql(u8, out.name, st.name)) {
                if (!std.mem.eql(u8, std.mem.trim(u8, out.type_name, " \t\r\n"), st.type_name)) {
                    return fail(reporter, event.location, "admission state field '{s}' type mismatch: input {s}, output {s}", .{ out.name, st.type_name, out.type_name });
                }
                found = true;
                break;
            }
        }
        if (!found) {
            return fail(reporter, event.location, "admission output field '{s}' has no matching state input", .{out.name});
        }
    }

    const projected_wrapper_path = try clonePathWithWrapperName(allocator, event.path);
    var implementation_count: usize = 0;
    var host_proc_count: usize = 0;
    var recursive_streaming = false;
    for (items) |*item| {
        switch (item.*) {
            .proc_decl => |*p| if (samePath(p.path, event.path)) {
                implementation_count += 1;
                host_proc_count += 1;
            },
            .immediate_impl => |*ii| {
                if (samePath(ii.event_path, event.path)) implementation_count += 1;
            },
            .flow => |*f| {
                if (f.impl_of) |impl| {
                    if (samePath(impl, event.path)) {
                        implementation_count += 1;
                        if (continuationsHitPath(&.{f.body}, projected_wrapper_path)) recursive_streaming = true;
                    }
                }
            },
            else => {},
        }
    }
    if (recursive_streaming) {
        return fail(reporter, event.location, "admission implementation must not recursively invoke its generated streaming wrapper", .{});
    }
    if (implementation_count != 1) {
        return fail(reporter, event.location, "admission tor must have exactly one implementation; found {d}", .{implementation_count});
    }
    if (host_proc_count != 0) {
        return fail(reporter, event.location, "admission tor implementation must be pure/runtime-emittable Koru, not a host proc", .{});
    }
    return try states.toOwnedSlice(allocator);
}

fn writeEscapedString(out: *std.ArrayList(u8), allocator: std.mem.Allocator, s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '"' => try out.appendSlice(allocator, "\\\""),
            '\n' => try out.appendSlice(allocator, "\\n"),
            else => try out.append(allocator, c),
        }
    }
}

fn appendProjectedCopy(out: *std.ArrayList(u8), allocator: std.mem.Allocator, surface_type: []const u8, source: []const u8) !void {
    return appendProjectedCopyMode(out, allocator, surface_type, source, .verbatim);
}

/// Leaf adaptation for the array-pointer migration: `.reference` prefixes `&`
/// (value storage passed into pointer Input fields), `.deref` suffixes `.*`
/// (admission-input pointers copied into owned Context storage), `.verbatim`
/// copies value-to-value. Record types recurse with the same mode.
fn appendProjectedCopyMode(out: *std.ArrayList(u8), allocator: std.mem.Allocator, surface_type: []const u8, source: []const u8, mode: enum { verbatim, reference, deref, materialize }) !void {
    const t = std.mem.trim(u8, surface_type, " \t\r\n");
    if (t.len > 0 and t[0] == '{') {
        const parsed = try parseRecordType(allocator, t);
        if (parsed) |fields| {
            try out.appendSlice(allocator, ".{ ");
            for (fields, 0..) |f, i| {
                if (i > 0) try out.appendSlice(allocator, ", ");
                try out.appendSlice(allocator, ".");
                try out.appendSlice(allocator, f.name);
                try out.appendSlice(allocator, " = ");
                const child = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ source, f.name });
                try appendProjectedCopyMode(out, allocator, f.type_name, child, mode);
            }
            try out.appendSlice(allocator, " }");
            return;
        }
    }
    const is_fixed_array = t.len > 1 and t[0] == '[' and t[1] >= '0' and t[1] <= '9';
    if (is_fixed_array and mode == .reference) try out.appendSlice(allocator, "&");
    if (is_fixed_array and mode == .materialize) try out.appendSlice(allocator, "__koru_materialize_array(");
    try out.appendSlice(allocator, source);
    if (is_fixed_array and mode == .deref) try out.appendSlice(allocator, ".*");
    if (is_fixed_array and mode == .materialize) try out.appendSlice(allocator, ")");
}

fn generateWrapper(
    allocator: std.mem.Allocator,
    event: *ast.EventDecl,
    states: []const StateField,
    module_name: ?[]const u8,
    main_module_name: []const u8,
) !struct { decl: ast.Item, proc: ast.Item, path: ast.DottedPath } {
    const wrapper_path = try clonePathWithWrapperName(allocator, event.path);

    var input_fields = std.ArrayList(ast.Field){ .items = &.{}, .capacity = 0 };
    const fixed = [_]struct { n: []const u8, t: []const u8 }{
        .{ .n = "scope", .t = "string" },
        .{ .n = "capability", .t = "i64" },
        .{ .n = "argcount", .t = "i64" },
        .{ .n = "fieldrows", .t = "[8]i64" },
        .{ .n = "kinds", .t = "[8]i64" },
        .{ .n = "plainints", .t = "[8]i64" },
    };
    for (fixed) |f| {
        try input_fields.append(allocator, .{ .name = try allocator.dupe(u8, f.n), .type = try allocator.dupe(u8, f.t) });
    }
    for (states) |st| {
        if (std.mem.eql(u8, st.name, "scope")) continue;
        try input_fields.append(allocator, .{ .name = try allocator.dupe(u8, st.name), .type = try allocator.dupe(u8, st.type_name) });
    }

    var rt = std.ArrayList(u8){ .items = &.{}, .capacity = 0 };
    try rt.appendSlice(allocator, "{ kind: i64, plainint: i64, outcome: i64");
    for (states) |st| {
        try rt.appendSlice(allocator, ", ");
        try rt.appendSlice(allocator, st.name);
        try rt.appendSlice(allocator, ": ");
        try rt.appendSlice(allocator, st.type_name);
    }
    try rt.appendSlice(allocator, " }");

    const anns = try allocator.alloc([]const u8, 1);
    anns[0] = "retain";
    const wrapper_decl = ast.Item{ .event_decl = .{
        .path = wrapper_path,
        .input = .{ .fields = try input_fields.toOwnedSlice(allocator) },
        .branches = &.{},
        .return_type = try rt.toOwnedSlice(allocator),
        .is_public = event.is_public,
        .annotations = anns,
        .location = event.location,
        .module = try allocator.dupe(u8, event.module),
    } };

    const prefix = try buildModulePrefix(allocator, module_name, main_module_name);
    const ename = try eventStructName(allocator, event.path);
    const wname = try eventStructName(allocator, wrapper_path);
    const wrapper_input_type = try std.fmt.allocPrint(allocator, "{s}.{s}_event.Input", .{ prefix, wname });

    var body = std.ArrayList(u8){ .items = &.{}, .capacity = 0 };
    try body.appendSlice(allocator, "const __koru_admission_projection = struct {\n");
    try body.appendSlice(allocator, "    const Context = struct {\n        active: bool = false,\n");
    for (states) |st| {
        try body.appendSlice(allocator, "        ");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, ": ");
        try body.appendSlice(allocator, "if (@typeInfo(@TypeOf(@as(");
        try body.appendSlice(allocator, wrapper_input_type);
        try body.appendSlice(allocator, ", undefined).");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, ")) == .pointer and @typeInfo(@typeInfo(@TypeOf(@as(");
        try body.appendSlice(allocator, wrapper_input_type);
        try body.appendSlice(allocator, ", undefined).");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, ")).pointer.child) == .array) @typeInfo(@TypeOf(@as(");
        try body.appendSlice(allocator, wrapper_input_type);
        try body.appendSlice(allocator, ", undefined).");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, ")).pointer.child else @TypeOf(@as(");
        try body.appendSlice(allocator, wrapper_input_type);
        try body.appendSlice(allocator, ", undefined).");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, "),\n");
    }
    try body.appendSlice(allocator, "    };\n");
    try body.appendSlice(allocator, "    fn admit(ctx_ptr: *anyopaque, delivery: koru_std.koru_runtime.EffectDelivery) anyerror!void {\n");
    try body.appendSlice(allocator, "        const ctx = @as(*Context, @ptrCast(@alignCast(ctx_ptr)));\n");
    try body.appendSlice(allocator, "        if (ctx.active) return error.AdmissionProjectionReentered;\n");
    try body.appendSlice(allocator, "        ctx.active = true;\n        defer ctx.active = false;\n");
    try body.appendSlice(allocator, "        const next = ");
    try body.appendSlice(allocator, prefix);
    try body.appendSlice(allocator, ".");
    try body.appendSlice(allocator, ename);
    try body.appendSlice(allocator, "_event.handler(&.{\n");
    for (states) |st| {
        try body.appendSlice(allocator, "            .");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, " = ");
        const source = try std.fmt.allocPrint(allocator, "ctx.{s}", .{st.name});
        try appendProjectedCopyMode(&body, allocator, st.type_name, source, .reference);
        try body.appendSlice(allocator, ",\n");
    }
    try body.appendSlice(allocator, "            .effect = delivery.effect,\n            .ordinal = delivery.ordinal,\n            .kind = delivery.kind,\n            .plainint = delivery.plainint,\n        });\n");
    for (states) |st| {
        try body.appendSlice(allocator, "        ctx.");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, " = ");
        const source = try std.fmt.allocPrint(allocator, "next.{s}", .{st.name});
        try appendProjectedCopyMode(&body, allocator, st.type_name, source, .deref);
        try body.appendSlice(allocator, ";\n");
    }
    try body.appendSlice(allocator, "    }\n};\n");

    try body.appendSlice(allocator, "const __koru_scope_result = koru_std.koru_runtime.get_scope_event.handler(&.{ .name = scope });\n");
    try body.appendSlice(allocator, "const __koru_scope = switch (__koru_scope_result) { .scope => |s| s, .not_found => @panic(\"admission projection: scope not found\") };\n");
    try body.appendSlice(allocator, "const __koru_dispatcher = __koru_scope.streaming_ordinal_dispatcher orelse @panic(\"admission projection: scope has no streaming ordinal dispatcher\");\n");
    try body.appendSlice(allocator, "var __koru_projection_ctx: __koru_admission_projection.Context = .{\n");
    for (states) |st| {
        try body.appendSlice(allocator, "    .");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, " = ");
        try appendProjectedCopyMode(&body, allocator, st.type_name, st.name, .deref);
        try body.appendSlice(allocator, ",\n");
    }
    try body.appendSlice(allocator, "};\n");
    try body.appendSlice(allocator, "const __koru_sink = koru_std.koru_runtime.DeliveryAdmissionSink{ .ctx = @as(*anyopaque, @ptrCast(&__koru_projection_ctx)), .admit = &__koru_admission_projection.admit };\n");
    try body.appendSlice(allocator, "const __koru_terminal = koru_std.koru_runtime.invoke_ordinal_stream_event.handler(&.{ .dispatcher = __koru_dispatcher, .sink = __koru_sink, .capability = capability, .argcount = argcount, .fieldrows = fieldrows, .kinds = kinds, .plainints = plainints });\n");
    try body.appendSlice(allocator, "return .{ .kind = __koru_terminal.kind, .plainint = __koru_terminal.plainint, .outcome = __koru_terminal.outcome");
    for (states) |st| {
        try body.appendSlice(allocator, ", .");
        try body.appendSlice(allocator, st.name);
        try body.appendSlice(allocator, " = ");
        const source = try std.fmt.allocPrint(allocator, "__koru_projection_ctx.{s}", .{st.name});
        try appendProjectedCopyMode(&body, allocator, st.type_name, source, .materialize);
    }
    try body.appendSlice(allocator, " };\n");

    const proc_anns = try allocator.alloc([]const u8, 1);
    proc_anns[0] = "retain";
    const wrapper_proc = ast.Item{ .proc_decl = .{
        .path = wrapper_path,
        .body = .{ .text = try body.toOwnedSlice(allocator), .location = event.location, .scope = .{ .bindings = &.{} } },
        .annotations = proc_anns,
        .target = try allocator.dupe(u8, "zig"),
        .location = event.location,
        .module = try allocator.dupe(u8, event.module),
    } };
    return .{ .decl = wrapper_decl, .proc = wrapper_proc, .path = wrapper_path };
}

fn processItems(
    allocator: std.mem.Allocator,
    items: []const ast.Item,
    module_name: ?[]const u8,
    main_module_name: []const u8,
    reporter: ?*errors.ErrorReporter,
) ![]const ast.Item {
    var out = try std.ArrayList(ast.Item).initCapacity(allocator, items.len + 2);
    for (items) |item| {
        switch (item) {
            .module_decl => |mod| {
                var new_mod = mod;
                new_mod.items = try processItems(allocator, mod.items, mod.logical_name, main_module_name, reporter);
                try out.append(allocator, .{ .module_decl = new_mod });
            },
            .event_decl => |event_const| {
                var event = event_const;
                if (event.hasAnnotation("admission")) {
                    const states = try validateAndPlan(allocator, items, &event, reporter);
                    const generated = try generateWrapper(allocator, &event, states, module_name, main_module_name);
                    for (items) |other| switch (other) {
                        .event_decl => |e| if (samePath(e.path, generated.path)) {
                            return fail(reporter, event.location, "generated admission streaming wrapper name collides with an existing tor", .{});
                        },
                        else => {},
                    };
                    event.annotations = try dupeAnnotationsWithRetain(allocator, event.annotations);
                    try out.append(allocator, .{ .event_decl = event });
                    try out.append(allocator, generated.decl);
                    try out.append(allocator, generated.proc);
                } else {
                    try out.append(allocator, item);
                }
            },
            else => try out.append(allocator, item),
        }
    }
    return try out.toOwnedSlice(allocator);
}

/// Validate every annotated admission tor and splice its compiler-owned
/// streaming wrapper declaration/implementation into the same module tree.
pub fn projectProgram(
    allocator: std.mem.Allocator,
    program: *const ast.Program,
    reporter: ?*errors.ErrorReporter,
) Error!bool {
    const mutable = @constCast(program);
    const before = program.items.len;
    mutable.items = try processItems(allocator, program.items, null, program.main_module_name, reporter);
    return mutable.items.len != before;
}

test "record type parser reads flat fields" {
    const allocator = std.testing.allocator;
    const fields = (try parseRecordType(allocator, "{ count: i64, scope: string }")).?;
    try std.testing.expectEqual(@as(usize, 2), fields.len);
    try std.testing.expectEqualStrings("count", fields[0].name);
    try std.testing.expectEqualStrings("i64", fields[0].type_name);
}
