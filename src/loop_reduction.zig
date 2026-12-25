// Structural reductions after custody, flow and purity checking. Never infer
// a function's behavior from its name. Resolve one local implementation and
// reject variants, taps, conditions and extra uses before changing anything.
const std = @import("std");
const ast = @import("ast");
const Text = []const u8;
const Cont = ast.Continuation;
const Call = ast.Invocation;
const Path = ast.DottedPath;
const Expr = ast.Expression;
const max = std.math.maxInt(i64);

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

const Scale = struct {
    factor: i64,
    modulus: i64,

    // Bound both intermediate products, including the one in the unfused
    // program. The signed fallback must keep the original overflow checks.
    fn square(factor: i64, modulus: i64) ?Scale {
        if (factor < 2 or modulus < 2 or factor > @divTrunc(max, factor) or
            modulus - 1 > @divTrunc(max, factor)) return null;
        return .{ .factor = factor, .modulus = modulus };
    }

    fn limit(self: Scale) i64 {
        return @divTrunc(max, self.factor * self.factor);
    }
};

test "composition bounds both products and keeps boundary inputs" {
    try std.testing.expect(Scale.square(0, 7) == null);
    try std.testing.expect(Scale.square(max, 7) == null);
    try std.testing.expect(Scale.square(7, max) == null);
    for ([_]i64{ 2, 7, 31, 12345 }) |a| {
        const p = Scale.square(a, 101).?;
        for ([_]i64{ 0, 1, 100, p.limit() }) |x| {
            try std.testing.expectEqual(@rem(@rem(x * a, 101) * a, 101), @rem(x * (a * a), 101));
        }
        try std.testing.expect(@mulWithOverflow(p.limit() + 1, a * a)[1] == 1);
    }
}

fn clean(c: *const Cont) bool {
    return c.condition == null and c.post_condition == null and c.produce.len == 0 and
        c.destructure.len == 0 and !c.is_catchall and c.binding_annotations.len == 0;
}

fn call(c: *const Cont) ?*const Call {
    if (!clean(c) or c.node == null or c.node.? != .invocation) return null;
    const v = &c.node.?.invocation;
    if (v.variant != null or v.preamble_code != null or v.inserted_by_tap or v.from_opaque_tap or
        v.annotations.len != 0 or v.return_binding_annotations.len != 0 or v.return_destructure.len != 0) return null;
    return v;
}

fn next(c: *const Cont) ?*const Cont {
    if (c.continuations.len != 1) return null;
    const child = &c.continuations[0];
    if (child.branch.len != 0 or child.binding != null or !clean(child)) return null;
    return child;
}

fn returns(c: *const Cont, value: Text) bool {
    if (!clean(c) or c.continuations.len != 0) return false;
    return switch (c.node orelse return false) {
        .expression => |e| eq(e, value),
        .branch_constructor => |b| b.is_bare_return and eq(b.plain_value orelse return false, value),
        else => false,
    };
}

pub fn Pass(comptime shared: type) type {
    return struct {
        const Self = @This();
        items: []const ast.Item,
        alloc: std.mem.Allocator,

        const Definition = struct {
            decl: *const ast.EventDecl,
            flow: ?*const ast.Flow,
            immediate: ?Text,
        };

        fn resolve(self: Self, path: Path) ?Definition {
            if (path.segments.len != 1) return null;
            var decl: ?*const ast.EventDecl = null;
            var body: ?*const ast.Flow = null;
            var expr: ?Text = null;
            for (self.items) |*item| switch (item.*) {
                .event_decl => |*d| if (shared.same(&d.path, &path)) {
                    if (decl != null or d.annotations.len != 0 or d.branches.len != 0 or d.return_phantom != null or d.is_threaded_dirty) return null;
                    decl = d;
                },
                .flow => |*f| if (f.impl_of != null and shared.same(&f.impl_of.?, &path)) {
                    if (body != null or f.pre_label != null or f.preamble_code != null or
                        f.impl_variant != null or f.annotations.len != 0) return null;
                    body = f;
                },
                .immediate_impl => |*im| if (shared.same(&im.event_path, &path)) {
                    if (expr != null or !im.value.is_bare_return or im.annotations.len != 0) return null;
                    expr = im.value.plain_value orelse return null;
                },
                .proc_decl => |*p| if (shared.same(&p.path, &path)) return null,
                else => {},
            };
            if ((expr == null) == (body == null)) return null;
            return .{ .decl = decl orelse return null, .flow = body, .immediate = expr };
        }

        fn parse(self: Self, comptime Parser: type, text: Text) ?*Expr {
            var p = Parser.init(self.alloc, text);
            defer p.deinit();
            return p.parseAll() catch null;
        }

        fn usable(name: Text) bool {
            return shared.nameOk(name) and !std.zig.primitives.isPrimitive(name) and
                !std.mem.startsWith(u8, name, "__koru_") and !eq(name, "_");
        }

        fn scalar(d: *const ast.EventDecl) bool {
            if (!eq(d.return_type orelse return false, "i64")) return false;
            for (d.input.fields) |f| {
                if (!eq(f.type, "i64") or f.phantom != null or f.module_path != null or
                    !usable(f.name)) return false;
            }
            return true;
        }

        const Composition = struct { scale: Scale, input: Text };

        fn composition(self: Self, comptime Parser: type, def: Definition) ?Composition {
            const f = def.flow orelse return null;
            const fields = def.decl.input.fields;
            if (!scalar(def.decl) or fields.len < 1 or fields.len > 2 or f.inline_body != null) return null;
            const first = plain(&f.body) orelse return null;
            const link = next(&f.body) orelse return null;
            const second = plain(link) orelse return null;
            if (first.args.len != 1 or second.args.len != 1 or
                !shared.same(&first.path, &second.path) or !eq(second.args[0].value, first.return_binding orelse return null) or
                !returns(next(link) orelse return null, second.return_binding orelse return null)) return null;
            const step = self.resolve(first.path) orelse return null;
            if (!scalar(step.decl) or step.decl.input.fields.len != 1) return null;
            const arg = step.decl.input.fields[0].name;
            const root = self.parse(Parser, step.immediate orelse return null) orelse return null;
            defer root.deinit(self.alloc);
            const rem = switch (root.node) { .builtin_call => |b| b, else => return null };
            if (!eq(rem.name, "rem") or rem.args.len != 2) return null;
            const mul = switch (shared.ungroup(rem.args[0]).node) { .binary => |b| b, else => return null };
            if (mul.op != .multiply or !shared.ident(mul.left, arg)) return null;
            const scale = Scale.square(shared.number(mul.right) orelse return null, shared.number(rem.args[1]) orelse return null) orelse return null;
            const input = self.parse(Parser, first.args[0].value) orelse return null;
            defer input.deinit(self.alloc);
            if (fields.len == 1) {
                if (!shared.ident(input, fields[0].name)) return null;
            } else {
                const sum = switch (input.node) { .binary => |b| b, else => return null };
                if (sum.op != .add or !shared.ident(sum.left, fields[0].name) or !shared.ident(sum.right, fields[1].name)) return null;
            }
            return .{ .scale = scale, .input = first.args[0].value };
        }

        fn compose(self: Self, comptime Parser: type, flow: *ast.Flow) void {
            if (flow.impl_of == null or flow.inline_body != null) return;
            // Filter locally before looking up declarations across the module.
            const first = plain(&flow.body) orelse return;
            const second = plain(next(&flow.body) orelse return) orelse return;
            if (!shared.same(&first.path, &second.path)) return;
            const def = self.resolve(flow.impl_of.?) orelse return;
            const comp = self.composition(Parser, def) orelse return;
            const p = comp.scale;
            flow.inline_body = std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\const __koru_compose_rem: i64 = {s};
                \\if (__koru_compose_rem >= 0 and __koru_compose_rem <= {d})
                \\    return @intCast((@as(u64, @intCast(__koru_compose_rem)) * {d}) % {d});
                \\return @rem(@rem(__koru_compose_rem * {d}, {d}) * {d}, {d});
                \\
            , .{ comp.input, p.limit(), p.factor * p.factor, p.modulus, p.factor, p.modulus, p.factor, p.modulus }) catch return;
            // An inline body replaces the head call only. Both bindings and
            // the final return are already accounted for in the replacement.
            flow.invMut().return_binding = null;
            flow.body.continuations = &.{};
        }

        const map_module = "std.string-map";
        const Bin = struct { key: Text, binding: ?Text = null, weight: ?i64 = null };

        fn named(v: *const Call, module: Text, name: Text) bool {
            return eq(v.path.module_qualifier orelse "", module) and v.path.segments.len == 1 and eq(v.path.segments[0], name);
        }

        fn plain(c: *const Cont) ?*const Call {
            const v = call(c) orelse return null;
            if (v.inline_body != null or v.marks.len != 0) return null;
            return v;
        }

        fn mapCall(c: *const Cont, name: Text, n: usize) ?*const Call {
            const v = plain(c) orelse return null;
            if (!named(v, map_module, name) or v.args.len != n or v.return_binding != null) return null;
            for (v.args, 0..) |arg, i| {
                if (!eq(arg.name, ([_]Text{ "m", "k", "v" })[i])) return null;
            }
            return v;
        }

        fn pair(def: Definition, second: Text) bool {
            const fs = def.decl.input.fields;
            return fs.len == 2 and eq(fs[0].module_path orelse "", map_module) and
                eq(fs[0].type, "*Map_string_i64") and eq(fs[0].phantom orelse "", "map") and
                eq(fs[1].type, second) and fs[1].phantom == null;
        }

        // Only canonical byte literals. Distinct source spellings involving
        // escapes can denote the same key and must not get separate bits.
        fn keyLiteral(arg: ast.Arg) ?Text {
            const raw = arg.value;
            if (raw.len < 2 or raw[0] != '"' or raw[raw.len - 1] != '"' or
                std.mem.indexOfAny(u8, raw[1 .. raw.len - 1], "\\\"{}") != null) return null;
            const e = arg.parsed_expression orelse return null;
            if (e.node != .literal or e.node.literal != .string or !eq(e.node.literal.string, raw[1 .. raw.len - 1])) return null;
            return raw;
        }

        fn increment(c: *const Cont, map: Text) ?Text {
            const get = mapCall(c, "get", 2) orelse return null;
            if (!eq(get.args[0].value, map) or c.continuations.len != 2) return null;
            const key = keyLiteral(get.args[1]) orelse return null;
            for (c.continuations, 0..) |*arm, i| {
                const set = mapCall(arm, "set", 3) orelse return null;
                if (arm.continuations.len != 0 or !eq(set.args[0].value, map) or !eq(set.args[1].value, key)) return null;
                const e = set.args[2].parsed_expression orelse return null;
                if (i == 0) {
                    if (!eq(arm.branch, "value") or e.node != .binary) return null;
                    const b = e.node.binary;
                    if (b.op != .add or !shared.ident(b.left, arm.binding orelse return null) or
                        shared.number(b.right) != 1) return null;
                } else if (!eq(arm.branch, "missing") or shared.number(e) != 1) return null;
            }
            return key;
        }

        // A closed dispatch covers 0..n-2 and a default. On the fast path
        // the selector is a nonnegative remainder less than n.
        fn dispatch(def: Definition, bins: []Bin) bool {
            if (!pair(def, "i64") or def.decl.return_type != null) return false;
            const fields = def.decl.input.fields;
            const f = def.flow orelse return false;
            var c = &f.body;
            for (bins, 0..) |*bin, i| {
                var arm = c;
                if (i + 1 < bins.len) {
                    const cond = call(c) orelse return false;
                    if (!named(cond, "std.control", "if") or cond.args.len != 1 or c.continuations.len != 2 or
                        !eq(c.continuations[0].branch, "then") or !eq(c.continuations[1].branch, "else")) return false;
                    const e = cond.args[0].parsed_expression orelse return false;
                    if (e.node != .binary or e.node.binary.op != .equal or !shared.ident(e.node.binary.left, fields[1].name) or
                        shared.number(e.node.binary.right) != @as(i64, @intCast(i))) return false;
                    arm = &c.continuations[0];
                    c = &c.continuations[1];
                }
                const key = increment(arm, fields[0].name) orelse return false;
                for (bins[0..i]) |earlier| if (eq(earlier.key, key)) return false;
                bin.* = .{ .key = key };
            }
            return true;
        }

        fn readsCount(def: Definition) bool {
            if (!pair(def, "string") or !eq(def.decl.return_type orelse "", "i64")) return false;
            const f = def.flow orelse return false;
            if (f.inline_body != null) return false;
            const get = mapCall(&f.body, "get", 2) orelse return false;
            for (def.decl.input.fields, get.args) |field, arg| if (!eq(field.name, arg.value)) return false;
            const arms = f.body.continuations;
            return arms.len == 2 and eq(arms[0].branch, "value") and returns(&arms[0], arms[0].binding orelse return false) and
                eq(arms[1].branch, "missing") and returns(&arms[1], "0");
        }

        // Require each count exactly once with a nonnegative coefficient.
        // Bounding every weight by max / iterations also bounds every partial
        // sum, since each iteration contributes to exactly one bin.
        fn weights(root: *const Expr, bins: []Bin, bound: i64) bool {
            const e = shared.ungroup(root);
            if (e.node != .binary) return false;
            const b = e.node.binary;
            if (b.op == .add) return weights(b.left, bins, bound) and weights(b.right, bins, bound);
            if (b.op != .multiply) return false;
            const w = shared.number(b.left) orelse return false;
            if (w < 0 or w > bound) return false;
            for (bins) |*bin| {
                if (!shared.ident(b.right, bin.binding orelse return false)) continue;
                if (bin.weight != null) return false;
                bin.weight = w;
                return true;
            }
            return false;
        }

        const Report = struct { print: *Call, body: Text };

        fn report(self: Self, comptime Parser: type, done: *const Cont, map: Text, bins: []Bin, limit: i64) ?Report {
            var c = done;
            const reader = plain(c) orelse return null;
            const def = self.resolve(reader.path) orelse return null;
            if (!readsCount(def)) return null;
            for (0..bins.len) |_| {
                const read = plain(c) orelse return null;
                if (!shared.same(&read.path, &reader.path) or read.args.len != 2 or !eq(read.args[0].value, map)) return null;
                const key = keyLiteral(read.args[1]) orelse return null;
                const binding = read.return_binding orelse return null;
                for (bins) |*bin| {
                    if (!eq(bin.key, key)) continue;
                    if (bin.binding != null or !usable(binding)) return null;
                    bin.binding = binding;
                    break;
                } else return null;
                c = next(c) orelse return null;
            }
            const free = mapCall(c, "free", 1) orelse return null;
            if (!eq(free.args[0].value, map)) return null;
            c = next(c) orelse return null;
            const print = call(c) orelse return null;
            const path = print.path;
            if (c.continuations.len != 0 or !eq(path.module_qualifier orelse "", "std.io") or path.segments.len != 2 or
                !eq(path.segments[0], "print") or !eq(path.segments[1], "impl") or print.args.len != 1) return null;

            // Parse the original expression, then require exact agreement with
            // the one decimal argument emitted by std/io. Keep its writer.
            const src = print.args[0].value;
            if (!std.mem.startsWith(u8, src, "\"{{") or !std.mem.endsWith(u8, src, "}}\"") or src.len < 9) return null;
            const hole = std.mem.trim(u8, src[3 .. src.len - 3], " \t");
            if (!std.mem.endsWith(u8, hole, ":d")) return null;
            const expr = std.mem.trim(u8, hole[0 .. hole.len - 2], " \t");
            const tree = self.parse(Parser, expr) orelse return null;
            defer tree.deinit(self.alloc);
            if (!weights(tree, bins, @divTrunc(max, limit))) return null;
            for (bins) |bin| if (bin.weight == null) return null;
            const code = print.inline_body orelse return null;
            const suffix = std.fmt.allocPrint(self.alloc, ".{{{s}}});", .{expr}) catch return null;
            if (!std.mem.endsWith(u8, code, suffix)) return null;
            const body = std.fmt.allocPrint(self.alloc, "{s}.{{__koru_hist_tail + ({s})}});", .{ code[0 .. code.len - suffix.len], expr }) catch return null;
            return .{ .print = @constCast(print), .body = body };
        }

        fn indexArg(e: *const Expr, index: Text) bool {
            if (e.node != .builtin_call) return false;
            const cast = e.node.builtin_call;
            if (!eq(cast.name, "as") or cast.args.len != 2 or !shared.ident(cast.args[0], "i64") or
                cast.args[1].node != .builtin_call) return false;
            const inner = cast.args[1].node.builtin_call;
            return eq(inner.name, "intCast") and inner.args.len == 1 and shared.ident(inner.args[0], index);
        }

        fn matchesArgs(v: *const Call, def: Definition) bool {
            if (v.args.len != def.decl.input.fields.len) return false;
            for (v.args, def.decl.input.fields) |a, f| if (!eq(a.name, f.name)) return false;
            return true;
        }

        const Source = struct {
            base: Text = "0",
            scale: ?Scale = null,
            slot: Text,
            size: usize,
            bump: *Call,
        };

        // Accept the induction variable directly or through a proven scalar
        // composition. No arbitrary producer is skipped in the folded loop.
        fn source(self: Self, comptime Parser: type, each: *const Cont, map: Text) ?Source {
            const index = each.binding orelse return null;
            var c = each;
            var base: Text = "0";
            var scale: ?Scale = null;
            const first = plain(c) orelse return null;
            if (first.args.len == 2) {
                const mix = self.resolve(first.path) orelse return null;
                if (!matchesArgs(first, mix) or !indexArg(first.args[1].parsed_expression orelse return null, index)) return null;
                scale = (self.composition(Parser, mix) orelse return null).scale;
                base = first.args[0].value;
                const arg = first.args[0].parsed_expression orelse return null;
                if (shared.number(arg)) |n| {
                    if (n < 0) return null;
                } else if (!usable(base) or !shared.ident(arg, base) or eq(base, index) or eq(base, map)) return null;
                c = next(c) orelse return null;
            }
            const slot = plain(c) orelse return null;
            const def = self.resolve(slot.path) orelse return null;
            if (!scalar(def.decl) or slot.args.len != 1 or !matchesArgs(slot, def)) return null;
            const arg = slot.args[0].parsed_expression orelse return null;
            if (scale != null) {
                if (!shared.ident(arg, first.return_binding orelse return null)) return null;
            } else if (!indexArg(arg, index)) return null;
            const expr = self.parse(Parser, def.immediate orelse return null) orelse return null;
            defer expr.deinit(self.alloc);
            if (expr.node != .builtin_call) return null;
            const rem = expr.node.builtin_call;
            if (!eq(rem.name, "rem") or rem.args.len != 2 or !shared.ident(rem.args[0], def.decl.input.fields[0].name)) return null;
            const size = shared.number(rem.args[1]) orelse return null;
            if (size < 2 or size > 63) return null;
            const k = slot.return_binding orelse return null;
            const last = next(c) orelse return null;
            const bump = plain(last) orelse return null;
            if (!usable(k) or last.continuations.len != 0 or bump.args.len != 2 or bump.return_binding != null or
                !eq(bump.args[0].value, map) or !eq(bump.args[1].value, k)) return null;
            return .{ .base = base, .scale = scale, .slot = k, .size = @intCast(size), .bump = @constCast(bump) };
        }

        fn histogram(self: Self, comptime Parser: type, arm: *const Cont) !void {
            const map = arm.binding orelse return;
            const loop = call(arm) orelse return;
            if (!named(loop, "std.control", "for") or loop.args.len != 1 or arm.continuations.len != 2 or
                loop.inline_body == null or loop.return_binding != null) return;
            const range = loop.args[0].value;
            if (!std.mem.startsWith(u8, range, "0..") or range.len == 3) return;
            for (range[3..]) |ch| if (!std.ascii.isDigit(ch)) return;
            const limit = std.fmt.parseInt(i64, range[3..], 10) catch return;
            if (limit <= 0 or limit > std.math.maxInt(u32)) return;
            const each = &arm.continuations[0];
            const done = &arm.continuations[1];
            if (!eq(each.branch, "each") or each.kind != .effect or !eq(done.branch, "done") or done.binding != null) return;
            const src = self.source(Parser, each, map) orelse return;
            const bump = self.resolve(src.bump.path) orelse return;
            var storage: [63]Bin = undefined;
            const bins = storage[0..src.size];
            if (!matchesArgs(src.bump, bump) or !dispatch(bump, bins)) return;
            const output = self.report(Parser, done, map, bins, limit) orelse return;

            const upper = if (src.scale) |p| p.limit() else max;
            if (upper < limit - 1) return;
            const full = (@as(u64, 1) << @intCast(src.size)) - 1;
            var buf: std.ArrayList(u8) = .empty;
            // Keep the original inserts (and their failure paths) until every
            // bucket exists. A partial vocabulary runs the original loop to
            // completion. After saturation get/set only changes a private count.
            try buf.print(self.alloc,
                \\//@koru:inline_stmt
                \\const __koru_hist_base: i64 = {s};
                \\const __koru_hist_ok = __koru_hist_base >= 0 and __koru_hist_base <= {d};
                \\var __koru_hist_seen: u64 = 0;
                \\var __koru_hist_pos: usize = 0;
                \\while (__koru_hist_pos < {d} and __koru_hist_seen != {d}) : (__koru_hist_pos += 1) {{
                \\    __koru_inline_scoped_0(__koru_hist_pos);
                \\}}
                \\var __koru_hist_tail: i64 = 0;
                \\for (__koru_hist_pos..{d}) |__koru_hist_i| {{
                \\    const __koru_hist_x: u64 = @as(u64, @bitCast(__koru_hist_base)) + __koru_hist_i;
                \\
            , .{ src.base, upper - (limit - 1), limit, full, limit });
            if (src.scale) |p| {
                try buf.print(self.alloc, "    const __koru_hist_y = (__koru_hist_x * {d}) % {d};\n", .{ p.factor * p.factor, p.modulus });
            } else try buf.appendSlice(self.alloc, "    const __koru_hist_y = __koru_hist_x;\n");
            try buf.print(self.alloc, "    const __koru_hist_slot = __koru_hist_y % {d};\n", .{src.size});
            const offset = bins[0].weight.?;
            const stride = bins[1].weight.? - offset;
            const affine = for (bins, 0..) |bin, i| {
                if (bin.weight.? != offset + @as(i128, stride) * i) break false;
            } else true;
            if (affine) {
                try buf.print(self.alloc, "    __koru_hist_tail += {d} + ({d}) * @as(i64, @intCast(__koru_hist_slot));\n", .{ offset, stride });
            } else {
                try buf.appendSlice(self.alloc, "    const __koru_hist_weights = [_]i64{");
                for (bins) |bin| try buf.print(self.alloc, "{d},", .{bin.weight.?});
                try buf.appendSlice(self.alloc, "};\n    __koru_hist_tail += __koru_hist_weights[@intCast(__koru_hist_slot)];\n");
            }
            try buf.appendSlice(self.alloc, "}\n__koru_continue_1\n");
            const prefix = try std.fmt.allocPrint(self.alloc,
                "if (__koru_hist_ok) {{ __koru_hist_seen |= @as(u64, 1) << @intCast({s}); }}\n", .{src.slot});
            const replacement = try buf.toOwnedSlice(self.alloc);
            src.bump.preamble_code = prefix;
            @constCast(loop).inline_body = replacement;
            output.print.inline_body = output.body;
        }

        // Compile a closed scalar decision tree. A helper may only decide
        // and return, so this proof never has to assume a callee is pure
        // to break a cycle. Recursive calls share one caller-owned table.
        const Memo = struct {
            pass: Self,
            def: Definition,
            buf: std.ArrayList(u8) = .empty,
            names: [16]shared.Rename = undefined,
            fork: bool = false,

            fn bind(m: *Memo, i: usize, name: Text, replacement: Text) !void {
                if (i >= m.names.len or !usable(name) or std.mem.startsWith(u8, name, "__") or
                    eq(name, "Key") or eq(name, "Slot") or eq(name, "main_module")) return error.Unsupported;
                for (m.names[0..i]) |r| if (eq(name, r.from)) return error.Unsupported;
                m.names[i] = .{ .from = name, .to = replacement };
            }

            fn expr(m: *Memo, comptime Parser: type, raw: Text, n: usize) !void {
                const a = m.pass.alloc;
                const e = m.pass.parse(Parser, raw) orelse return error.Unsupported;
                defer e.deinit(a);
                if (!closed(e, m.names[0..n])) return error.Unsupported;
                try shared.emitExpr(&m.buf, a, e, m.names[0..n]);
            }

            fn closed(e: *const Expr, env: []const shared.Rename) bool {
                return switch (shared.ungroup(e).node) {
                    .identifier => |id| for (env) |r| {
                        if (eq(id, r.from)) break true;
                    } else false,
                    .literal => shared.number(e) != null,
                    .binary => |b| switch (b.op) {
                        .add, .subtract, .multiply, .equal, .not_equal, .less,
                        .less_equal, .greater, .greater_equal => closed(b.left, env) and closed(b.right, env),
                        else => false,
                    },
                    else => false,
                };
            }

            fn tree(m: *Memo, comptime Parser: type, helper: bool) !void {
                const f = m.def.flow orelse return error.Unsupported;
                const fields = m.def.decl.input.fields;
                if (!scalar(m.def.decl) or fields.len == 0 or fields.len > 3 or f.is_impl or
                    f.is_threaded_dirty or f.super_shape != null or !f.is_pure) return error.Unsupported;
                for (fields, 0..) |field, i| {
                    if (field.type_annotations.len != 0) return error.Unsupported;
                    try m.bind(i, field.name, ([_]Text{ "__key[0]", "__key[1]", "__key[2]" })[i]);
                }
                try m.arm(Parser, &f.body, f.inline_body, fields.len, 0, helper);
            }

            fn arm(m: *Memo, comptime Parser: type, c: *const Cont, template: ?Text, n: usize, calls: usize, helper: bool) anyerror!void {
                const a = m.pass.alloc;
                if (!clean(c) or c.binding != null or c.binding_marks.len != 0 or c.kind != .terminal or
                    c.condition_expr != null or c.is_transformed_subtree)
                    return error.Unsupported;
                if (c.continuations.len == 0) {
                    const value = switch (c.node orelse return error.Unsupported) {
                        .expression => |e| e,
                        .branch_constructor => |b| if (b.is_bare_return) b.plain_value orelse return error.Unsupported else return error.Unsupported,
                        else => return error.Unsupported,
                    };
                    if (calls == 1) return error.Unsupported;
                    if (calls >= 2) {
                        // A forwarded result belongs to the guard-paged flat
                        // continuation lowering. Require a real reduction.
                        const result = m.pass.parse(Parser, value) orelse return error.Unsupported;
                        defer result.deinit(a);
                        if (shared.ungroup(result).node != .binary) return error.Unsupported;
                        m.fork = true;
                    }
                    try m.buf.appendSlice(a, if (calls == 0) "return " else "const __value: i64 = ");
                    try m.expr(Parser, value, n);
                    try m.buf.appendSlice(a, ";\n");
                    // Never expose a partially evaluated result. Base cases
                    // bypass insertion so they cannot evict expensive states.
                    if (calls != 0) try m.buf.appendSlice(a,
                        \\__slot.* = .{ .key = __key, .value = __value, .valid = true };
                        \\return __value;
                        \\
                    );
                    return;
                }
                const v = call(c) orelse return error.Unsupported;
                if (v.marks.len != 0) return error.Unsupported;
                if (named(v, "std.control", "if")) {
                    if (v.args.len != 1 or v.return_binding != null or c.continuations.len != 2 or
                        !eq(c.continuations[0].branch, "then") or !eq(c.continuations[1].branch, "else")) return error.Unsupported;
                    // Decline guards already replaced by another optimization.
                    const code = template orelse v.inline_body orelse return error.Unsupported;
                    const expected = try std.mem.concat(a, u8, &.{
                        "//@koru:inline_stmt\n\n    if (", v.args[0].value,
                        ") {\n        __koru_continue_0\n    } else {\n        __koru_continue_1\n    }",
                    });
                    if (calls != 0 or !eq(code, expected)) return error.Unsupported;
                    try m.buf.appendSlice(a, "if (");
                    try m.expr(Parser, v.args[0].value, n);
                    try m.buf.appendSlice(a, ") {\n");
                    try m.arm(Parser, &c.continuations[0], null, n, calls, helper);
                    try m.buf.appendSlice(a, "} else {\n");
                    try m.arm(Parser, &c.continuations[1], null, n, calls, helper);
                    try m.buf.appendSlice(a, "}\n");
                    return;
                }
                if (helper or template != null or v.inline_body != null) return error.Unsupported;
                const recursive = shared.same(&v.path, &m.def.decl.path);
                const target = if (recursive) m.def else m.pass.resolve(v.path) orelse return error.Unsupported;
                const fields = target.decl.input.fields;
                if (fields.len != v.args.len) return error.Unsupported;
                const local = try std.fmt.allocPrint(a, "__v{d}", .{n});
                try m.bind(n, v.return_binding orelse return error.Unsupported, local);
                try m.buf.print(a, "const {s} = ", .{local});
                if (recursive) {
                    try m.buf.appendSlice(a, "__eval(__slots, .{");
                } else {
                    const name = v.path.segments[0];
                    if (calls != 0 or !usable(name) or !eq(v.path.module_qualifier orelse "", m.def.decl.path.module_qualifier orelse "")) return error.Unsupported;
                    var proof = Memo{ .pass = m.pass, .def = target };
                    defer proof.buf.deinit(a);
                    try proof.tree(Parser, true);
                    try m.buf.print(a, "main_module.{s}_event.handler(&.{{", .{name});
                }
                // Independent siblings only. Keep arguments on the same
                // axes, with one offset per edge. Tree walks that grow or
                // permute the keys are poor candidates for repeated states.
                var changed = false;
                for (fields, v.args) |field, arg| {
                    if (!eq(field.name, arg.name) or arg.phantom_type != null) return error.Unsupported;
                    if (recursive and !eq(field.name, arg.value)) {
                        const e = arg.parsed_expression orelse return error.Unsupported;
                        if (changed or e.node != .binary or e.node.binary.op != .subtract or
                            !shared.ident(e.node.binary.left, field.name)) return error.Unsupported;
                        const step = shared.ungroup(e.node.binary.right);
                        if (step.node != .identifier and (shared.number(step) orelse 0) <= 0) return error.Unsupported;
                        changed = true;
                    }
                    if (!recursive) try m.buf.print(a, ".{s} = ", .{field.name});
                    try m.expr(Parser, arg.value, n - calls);
                    try m.buf.appendSlice(a, ", ");
                }
                if (recursive and !changed) return error.Unsupported;
                try m.buf.print(a, "}});\n_ = &{s};\n", .{local});
                try m.arm(Parser, next(c) orelse return error.Unsupported, null, n + 1, calls + @as(usize, @intFromBool(recursive)), helper);
            }
        };

        fn memoize(self: Self, comptime Parser: type, flow: *ast.Flow) !void {
            const path = flow.impl_of orelse return;
            const head = call(&flow.body) orelse return;
            if (!named(head, "std.control", "if") or !hasFork(&flow.body, path, false)) return;
            const def = self.resolve(path) orelse return;
            var arena = std.heap.ArenaAllocator.init(self.alloc);
            defer arena.deinit();
            const a = arena.allocator();
            var m = Memo{ .pass = .{ .items = self.items, .alloc = a }, .def = def };
            try m.tree(Parser, false);
            if (!m.fork) return;

            const fields = def.decl.input.fields;
            var buf: std.ArrayList(u8) = .empty;
            try buf.print(a,
                \\//@koru:inline_stmt
                \\const __koru_memo = struct {{
                \\const Key = [{d}]i64;
                \\const Slot = struct {{ key: Key = undefined, value: i64 = undefined, valid: bool = false }};
                \\fn __eval(__slots: *[64]Slot, __key: Key) i64 {{
                \\const __hash =
            , .{fields.len});
            const factors = [_]u64{ 0x9e3779b97f4a7c15, 0xbf58476d1ce4e5b9, 0x94d049bb133111eb };
            for (fields, 0..) |_, i| {
                if (i > 0) try buf.appendSlice(a, " ^ ");
                try buf.print(a, "(@as(u64, @bitCast(__key[{d}])) *% 0x{x})", .{ i, factors[i] });
            }
            try buf.appendSlice(a,
                \\;
                \\const __slot = &__slots[@as(usize, @intCast(__hash >> 58))];
                \\if (__slot.valid and @import("std").mem.eql(i64, &__slot.key, &__key)) return __slot.value;
                \\
            );
            try buf.appendSlice(a, m.buf.items);
            try buf.appendSlice(a,
                \\}
                \\};
                \\var __koru_memo_slots: [64]__koru_memo.Slot = @splat(.{});
                \\return __koru_memo.__eval(&__koru_memo_slots, .{
            );
            for (fields) |field| try buf.print(a, "{s}, ", .{field.name});
            try buf.appendSlice(a, "});\n");
            flow.inline_body = try self.alloc.dupe(u8, buf.items);
            flow.body.continuations = &.{};
        }

        fn hasFork(c: *const Cont, path: Path, seen: bool) bool {
            const v = call(c) orelse return false;
            const recursive = shared.same(&v.path, &path);
            if (recursive and seen) return true;
            for (c.continuations) |*child| if (hasFork(child, path, seen or recursive)) return true;
            return false;
        }

        fn visit(self: Self, comptime Parser: type, c: *const Cont) void {
            if (mapCall(c, "new", 0) != null) {
                for (c.continuations) |*arm| {
                    if (eq(arm.branch, "map")) self.histogram(Parser, arm) catch {};
                }
            }
            for (c.continuations) |*child| self.visit(Parser, child);
        }

        pub fn run(program: *const ast.Program, alloc: std.mem.Allocator, comptime Parser: type) void {
            if (std.posix.getenv("KORU_COLLAPSE_OFF") != null) return;
            const self = Self{ .items = program.items, .alloc = alloc };
            for (self.items) |item| if (item == .event_tap) return;
            for (self.items) |*item| {
                if (item.* == .flow) self.visit(Parser, &item.flow.body);
            }
            for (@constCast(self.items)) |*item| {
                if (item.* != .flow) continue;
                self.compose(Parser, &item.flow);
                if (@import("root").CompilerEnv.hasFlag("release=fast") and !@import("root").CompilerEnv.hasFlag("debug"))
                    self.memoize(Parser, &item.flow) catch {};
            }
        }
    };
}
