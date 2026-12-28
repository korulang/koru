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

fn segmentTotal(fields: []const ast.Field, run: Text) ?ast.Field {
    if (fields.len != 2) return null;
    const i: usize = if (eq(fields[0].name, run)) 0 else 1;
    if (!eq(fields[i].name, run) or !eq(fields[i].expression_str orelse return null, "0") or
        eq(fields[1 - i].name, run)) return null;
    return fields[1 - i];
}

test "segment reset must clear the run and write just one other field" {
    const reset = ast.Field{ .name = "n", .type = "", .expression_str = "0" };
    const total = ast.Field{ .name = "sum", .type = "", .expression_str = "a.sum + a.n" };
    try std.testing.expectEqualStrings("sum", segmentTotal(&.{ reset, total }, "n").?.name);
    try std.testing.expectEqualStrings("sum", segmentTotal(&.{ total, reset }, "n").?.name);
    try std.testing.expect(segmentTotal(&.{ reset, reset }, "n") == null);
    try std.testing.expect(segmentTotal(&.{ reset, total }, "sum") == null);
    try std.testing.expect(segmentTotal(&.{ total, reset, total }, "n") == null);
}

fn affineLimit(factor: i64, offset: i64) ?i64 {
    if (factor <= 0 or offset <= 0 or factor & 1 == 0 or offset & 1 == 0) return null;
    return @divTrunc(max - offset, factor);
}

test "odd affine steps stay positive and even through the last safe input" {
    const limit = affineLimit(3, 1).?;
    try std.testing.expectEqual(max, 3 * limit + 1);
    try std.testing.expectEqual(max - 3, 3 * (limit - 1) + 1);
    try std.testing.expect(3 * @as(i128, limit + 1) + 1 > max);
    try std.testing.expectEqual(max - 3, affineLimit(1, 3).?);
    try std.testing.expectEqual(0, affineLimit(3, max).?);
    try std.testing.expect(affineLimit(0, 1) == null and affineLimit(3, -1) == null);
    try std.testing.expect(affineLimit(2, 1) == null and affineLimit(3, 2) == null);
}

// With nonnegative scores this bounds each vector lane, the horizontal
// sum and every intermediate scalar accumulation.
fn scoreBound(count: u32, scores: []const u8) ?i64 {
    return std.math.mul(u32, count, std.mem.max(u8, scores)) catch null;
}

test "finite scores fit every lane and the horizontal reduction" {
    const limit = std.math.maxInt(u32);
    try std.testing.expectEqual(limit, scoreBound(limit / 255, &.{ 0, 255 }).?);
    try std.testing.expect(scoreBound(limit / 255 + 1, &.{ 255, 1 }) == null);
    try std.testing.expectEqual(0, scoreBound(limit, &.{ 0, 0 }).?);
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

    fn vectorBaseLimit(self: Scale, count: u32) ?i64 {
        if (count < 16 or self.modulus > 1 << 31 or self.limit() < count - 1) return null;
        return self.limit() - (count - 1);
    }
};

test "vector guard bounds the last product and the unsigned lane addition" {
    const p = Scale.square(7, 101).?;
    const base = p.vectorBaseLimit(37).?;
    try std.testing.expectEqual(p.limit(), base + 36);
    try std.testing.expect(@mulWithOverflow(base + 37, @as(i64, 49))[1] == 1);
    try std.testing.expect(p.vectorBaseLimit(15) == null);
    try std.testing.expect(Scale.square(2, 1 << 31).?.vectorBaseLimit(16) != null);
    try std.testing.expect(Scale.square(2, (1 << 31) + 1).?.vectorBaseLimit(16) == null);
    try std.testing.expect(Scale.square(1000000000, 101).?.vectorBaseLimit(16) == null);
}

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

test "threshold crossing enters the rotation interval at either endpoint" {
    for (1..13) |up| {
        const a: i64 = @intCast(up);
        for (1..13) |down| {
            const b: i64 = @intCast(down);
            var start: i64 = -40;
            while (start <= 40) : (start += 1) {
                const cross = if (start < 0) 1 + @divTrunc(-1 - start, a) else 1 + @divTrunc(start, b);
                const entered = start + cross * (if (start < 0) a else -b);
                try std.testing.expect(entered >= -b and entered < a);
                var y = start;
                var n: i64 = 0;
                while (n <= cross + 2 * (a + b)) : (n += 1) {
                    if (n < cross) {
                        try std.testing.expectEqual(start < 0, y < 0);
                    } else {
                        try std.testing.expectEqual(y, @rem(entered + b + (n - cross) * a, a + b) - b);
                    }
                    y += if (y < 0) a else -b;
                }
            }
        }
    }
}

// Sum all digits of [0,end) one position at a time. At place p, each
// complete cycle contributes p copies of every digit. In the partial
// cycle, all digits below d occur p times and d occurs end % p times.
// Digit sum is at most the number itself, so even the largest u32
// prefix fits i64. Widen the intermediate products and the last stride.
fn digitPrefix(end: u32, radix: u32) i64 {
    std.debug.assert(radix >= 2);
    const b: i128 = radix;
    var total: i128 = 0;
    var p: i128 = 1;
    while (p < end) : (p *= b) {
        const q = @divTrunc(end, p);
        const cycles = @divTrunc(q, b);
        const d = @rem(q, b);
        total += p * @divExact(cycles * b * (b - 1) + d * (d - 1), 2) + d * @rem(end, p);
    }
    return @intCast(total);
}

test "digit prefixes include incomplete cycles and fit at the u32 endpoint" {
    for ([_]u32{ 2, 3, 7, 10, 16, 257 }) |base| {
        var sum: i64 = 0;
        for (0..4097) |i| {
            try std.testing.expectEqual(sum, digitPrefix(@intCast(i), base));
            var n = i;
            while (n != 0) : (n /= base) sum += @intCast(n % base);
        }
    }
    const end = std.math.maxInt(u32);
    try std.testing.expectEqual(@as(i64, end) * ((end - 1) / 2), digitPrefix(end, end));
    try std.testing.expectEqual((@as(i64, 16) << 32) - 32, digitPrefix(end, 2));
}

// Each positive square k² below end contributes one to every root
// from k² through end-1. k <= 65535, so the cubic product fits i64.
fn rootPrefix(end: u32) i64 {
    if (end == 0) return 0;
    const k: i64 = std.math.sqrt(end - 1);
    return k * end - @divExact(k * (k + 1) * (2 * k + 1), 6);
}

test "integer root prefixes count squares at exclusive endpoints" {
    var sum: i64 = 0;
    var root: i64 = 0;
    for (0..10001) |i| {
        try std.testing.expectEqual(sum, rootPrefix(@intCast(i)));
        if ((root + 1) * (root + 1) == i) root += 1;
        sum += root;
    }
    const end = std.math.maxInt(u32);
    try std.testing.expectEqual(65535, rootPrefix(end) - rootPrefix(end - 1));
}

// The scalar program must fit i64 even before reduction. Joining two
// residues in u64 is safe up to and including modulus 2^32.
fn productFits(modulus: i64, end: u32) bool {
    return end > 1 and modulus >= 2 and modulus <= 1 << 32 and
        modulus - 1 <= @divTrunc(max, @as(i64, end) - 1);
}

test "modular product protects both the scalar multiply and the lane join" {
    try std.testing.expect(productFits(1_000_000_007, 10_000_001));
    try std.testing.expect(!productFits(1, 64));
    try std.testing.expect(!productFits(17, 0));
    try std.testing.expect(productFits(1 << 32, (1 << 31) + 1));
    try std.testing.expect(!productFits(1 << 32, (1 << 31) + 2));
    try std.testing.expect(!productFits((1 << 32) + 1, 64));
}

test "growing remainder span ends at the first reduction or the range end" {
    for (2..18) |k| {
        for (1..65) |d| {
            for (0..d) |x| {
                for ([_]usize{ 1, 3, 64 }) |left| {
                    const span = if (x + k < d) @min((d - x - 2) / (k - 1), left) else 0;
                    var n: usize = 0;
                    var value = x;
                    while (n < left and value + k < d + n) : (n += 1) value += k;
                    try std.testing.expectEqual(n, span);
                    try std.testing.expectEqual(value, x + span * k);
                }
            }
        }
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

fn returnedValue(c: *const Cont) ?Text {
    if (!clean(c) or c.continuations.len != 0) return null;
    return switch (c.node orelse return null) {
        .expression => |e| e,
        .branch_constructor => |b| if (b.is_bare_return) b.plain_value else null,
        else => null,
    };
}

fn returns(c: *const Cont, value: Text) bool {
    return eq(returnedValue(c) orelse return false, value);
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
            return self.resolveLocal(path, false);
        }

        fn resolveLocal(self: Self, path: Path, allow_capture: bool) ?Definition {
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
                    if (body != null or f.pre_label != null or (!allow_capture and f.preamble_code != null) or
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

        // For consecutive inputs, y(i+16) = (y(i) + 16 * factor²) mod modulus.
        // Both operands are below modulus <= 2^31. The sum fits u32, and
        // min discards the wrapped subtraction exactly when the sum was smaller.
        fn vectorBlocks(self: Self, buf: *std.ArrayList(u8), p: Scale, limit: i64, divisor: u32, consumer: Text) !void {
            const factor = p.factor * p.factor;
            const step = @rem(@rem(factor, p.modulus) * 16, p.modulus);
            try buf.print(self.alloc,
                \\    const __koru_mod_V = @Vector(16, u32);
                \\    var __koru_mod_lanes: __koru_mod_V = undefined;
                \\    for (0..16) |__koru_mod_j| {{
                \\        const __koru_mod_x = @as(u64, @bitCast(__koru_mod_base)) + __koru_mod_pos + __koru_mod_j;
                \\        __koru_mod_lanes[__koru_mod_j] = @intCast((__koru_mod_x * {d}) % {d});
                \\    }}
                \\    while ({d} - __koru_mod_pos >= 16) : (__koru_mod_pos += 16) {{
                \\        const __koru_mod_values = __koru_mod_lanes % @as(__koru_mod_V, @splat({d}));
                \\        {s}
                \\        const __koru_mod_add = __koru_mod_lanes + @as(__koru_mod_V, @splat({d}));
                \\        __koru_mod_lanes = @min(__koru_mod_add, __koru_mod_add -% @as(__koru_mod_V, @splat({d})));
                \\    }}
                \\
            , .{ factor, p.modulus, limit, divisor, consumer, step, p.modulus });
        }

        // Bound even the horizontal sum of slots. report() already bounds
        // count * offset and abs(stride) * sum(slots) by count * max(weight).
        fn vectorHistogram(self: Self, buf: *std.ArrayList(u8), p: Scale, size: usize, limit: i64, offset: i64, stride: i64) !void {
            if (limit < 16 or p.modulus > 1 << 31 or
                @as(u64, @intCast(limit)) * (size - 1) > std.math.maxInt(u32)) return;
            try buf.print(self.alloc,
                \\if ({d} - __koru_hist_pos >= 16) {{
                \\    const __koru_mod_base = __koru_hist_base;
                \\    var __koru_mod_pos = __koru_hist_pos;
                \\    var __koru_hist_lanes: @Vector(16, u32) = @splat(0);
                \\
            , .{limit});
            try self.vectorBlocks(buf, p, limit, @intCast(size), "__koru_hist_lanes += __koru_mod_values;");
            try buf.print(self.alloc,
                \\    __koru_hist_tail = {d} * @as(i64, @intCast(__koru_mod_pos - __koru_hist_pos)) + ({d}) * @as(i64, @reduce(.Add, __koru_hist_lanes));
                \\    __koru_hist_pos = __koru_mod_pos;
                \\}}
                \\
            , .{ offset, stride });
        }

        // A scalar local or capture field cannot be changed by a grid store.
        // Never hoist an indexed read, call or reference to the induction variable.
        fn invariantBase(arg: ast.Arg, index: Text) bool {
            const e = arg.parsed_expression orelse return false;
            if (shared.number(e)) |n| return n >= 0;
            var parts = std.mem.splitScalar(u8, arg.value, '.');
            const root = parts.first();
            if (!usable(root) or eq(root, index)) return false;
            const field = parts.next() orelse return shared.ident(e, root);
            return parts.next() == null and usable(field) and e.node == .field_access and
                shared.ident(e.node.field_access.object, root) and eq(e.node.field_access.field, field);
        }

        const Bounds = struct { lo: u32, hi: u32 };

        fn literalRange(loop: *const Call) ?Bounds {
            if (loop.args.len != 1 or loop.return_binding != null) return null;
            var parts = std.mem.splitSequence(u8, loop.args[0].value, "..");
            const lo = parts.first();
            const hi = parts.next() orelse return null;
            if (parts.next() != null) return null;
            for ([_]Text{ lo, hi }) |part| {
                if (part.len == 0) return null;
                for (part) |ch| if (!std.ascii.isDigit(ch)) return null;
            }
            return .{ .lo = std.fmt.parseInt(u32, lo, 10) catch return null, .hi = std.fmt.parseInt(u32, hi, 10) catch return null };
        }

        fn rangeLimit(loop: *const Call) ?u32 {
            const bounds = literalRange(loop) orelse return null;
            return if (bounds.lo == 0) bounds.hi else null;
        }

        // A branch may advance just the tested cell, with no other work.
        fn turnStep(self: Self, comptime Parser: type, arm: *const Cont, target: Text, field: Text, up: bool) ?i64 {
            if (!clean(arm) or arm.continuations.len != 0 or arm.node == null or arm.node.? != .assignment) return null;
            const update = arm.node.?.assignment;
            if (!eq(update.target, target) or update.fields.len != 1 or !eq(update.fields[0].name, field)) return null;
            const expr = self.parse(Parser, update.fields[0].expression_str orelse return null) orelse return null;
            defer expr.deinit(self.alloc);
            const op = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return null };
            if (op.op != (if (up) ast.BinaryOperator.add else ast.BinaryOperator.subtract)) return null;
            const lhs = shared.ungroup(op.left);
            if (lhs.node != .field_access or !shared.ident(lhs.node.field_access.object, target) or
                !eq(lhs.node.field_access.field, field)) return null;
            const k = shared.number(op.right) orelse return null;
            return if (k > 0 and k <= std.math.maxInt(u32)) k else null;
        }

        // Relative to the threshold the two arms are y < 0 ? y + a : y - b.
        // Jump to the first sign change (or range end). From then on y stays
        // in [-b,a), where both updates are addition of a modulo a+b.
        fn thresholdLoop(self: Self, comptime Parser: type, each: *const Cont, index: Text, bounds: Bounds, template: *?Text) !void {
            if (bounds.hi <= bounds.lo or each.continuations.len != 2) return;
            const cond = call(each) orelse return;
            if (!named(cond, "std.control", "if") or cond.args.len != 1 or cond.return_binding != null or cond.marks.len != 0 or
                !eq(each.continuations[0].branch, "then") or !eq(each.continuations[1].branch, "else")) return;
            const expr = cond.args[0].parsed_expression orelse return;
            const test_op = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return };
            const low: usize = switch (test_op.op) {
                .less, .less_equal => 0,
                .greater, .greater_equal => 1,
                else => return,
            };
            const lhs = shared.ungroup(test_op.left);
            if (lhs.node != .field_access) return;
            const cell = lhs.node.field_access;
            if (cell.object.node != .identifier) return;
            const target = cell.object.node.identifier;
            if (!usable(target) or !usable(cell.field) or eq(target, index)) return;
            const moving = indexArg(test_op.right, index);
            const base: i64 = if (moving) bounds.lo else shared.number(test_op.right) orelse return;
            if (base < 0 or base > std.math.maxInt(u32)) return;
            // Normalize <= and > to a strict lower interval.
            const threshold = base + @as(i64, @intFromBool(test_op.op == .less_equal or test_op.op == .greater));
            const slope: i64 = @intFromBool(moving);
            const a = (self.turnStep(Parser, &each.continuations[low], target, cell.field, true) orelse return) - slope;
            const b = (self.turnStep(Parser, &each.continuations[1 - low], target, cell.field, false) orelse return) + slope;
            if (a <= 0) return;
            const n: i64 = bounds.hi - bounds.lo;

            // Each original step moves toward a u32 threshold, overshooting
            // by at most a u32 step. i128 covers even minInt(i64) - threshold
            // and the full trip count times a step. Keep other types scalar.
            template.* = try std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\if (@TypeOf({s}.{s}) == i64) {{
                \\    const __koru_turn_a: i128 = {d};
                \\    const __koru_turn_b: i128 = {d};
                \\    const __koru_turn_n: i128 = {d};
                \\    var __koru_turn_y = @as(i128, {s}.{s}) - {d};
                \\    const __koru_turn_low = __koru_turn_y < 0;
                \\    const __koru_turn_cross = if (__koru_turn_low)
                \\        1 + @divTrunc(-1 - __koru_turn_y, __koru_turn_a)
                \\    else 1 + @divTrunc(__koru_turn_y, __koru_turn_b);
                \\    __koru_turn_y += @min(__koru_turn_cross, __koru_turn_n) * (if (__koru_turn_low) __koru_turn_a else -__koru_turn_b);
                \\    if (__koru_turn_cross < __koru_turn_n) {{
                \\        const __koru_turn_rest = __koru_turn_n - __koru_turn_cross;
                \\        __koru_turn_y = @rem(__koru_turn_y + __koru_turn_b + __koru_turn_rest * __koru_turn_a, __koru_turn_a + __koru_turn_b) - __koru_turn_b;
                \\    }}
                \\    {s}.{s} = @intCast(__koru_turn_y + {d});
                \\}} else {{
                \\    for ({d}..{d}) |__koru_turn_i| {{
                \\        __koru_inline_scoped_0(__koru_turn_i);
                \\    }}
                \\}}
                \\__koru_continue_1
            , .{ target, cell.field, a, b, n, target, cell.field, threshold, target, cell.field, threshold + n * slope, bounds.lo, bounds.hi });
        }

        // Once the seed is in [0,m), the range proof covers every original
        // multiplication. Nonnegative residues can be regrouped. Apply the
        // seed exactly once at the join, then replay the original tail.
        fn modularProduct(self: Self, bounds: Bounds, template: *?Text, target: Text, field: Text, modulus: i64) !void {
            if (!productFits(modulus, bounds.hi)) return;
            template.* = try std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\var __koru_product_pos: usize = {d};
                \\const __koru_product_end: usize = {d};
                \\const __koru_product_m = {d};
                \\const __koru_product_seed = {s}.{s};
                \\if (@TypeOf(__koru_product_seed) == i64 and __koru_product_seed >= 0 and __koru_product_seed < __koru_product_m) {{
                \\    var __koru_product_lanes = [_]u64{{1}} ** 16;
                \\    while (__koru_product_end - __koru_product_pos >= 16) : (__koru_product_pos += 16) {{
                \\        inline for (0..16) |__koru_product_j| {{
                \\            const __koru_product_i = __koru_product_pos + __koru_product_j;
                \\            __koru_product_lanes[__koru_product_j] = (__koru_product_lanes[__koru_product_j] * __koru_product_i) % __koru_product_m;
                \\        }}
                \\    }}
                \\    var __koru_product_acc: u64 = @intCast(__koru_product_seed);
                \\    inline for (__koru_product_lanes) |__koru_product_part| {{
                \\        __koru_product_acc = (__koru_product_acc * __koru_product_part) % __koru_product_m;
                \\    }}
                \\    {s}.{s} = @intCast(__koru_product_acc);
                \\}}
                \\for (__koru_product_pos..__koru_product_end) |__koru_product_tail| {{
                \\    __koru_inline_scoped_0(__koru_product_tail);
                \\}}
                \\}}
                \\__koru_continue_1
            , .{ bounds.lo, bounds.hi, modulus, target, field, target, field });
        }

        fn reduceRemainder(self: Self, comptime Parser: type, each: *const Cont, index: Text, bounds: Bounds, template: *?Text) !void {
            if (bounds.hi <= bounds.lo or !clean(each) or
                each.continuations.len != 0 or each.node == null or each.node.? != .assignment) return;
            const update = each.node.?.assignment;
            if (update.fields.len != 1 or !usable(update.target) or eq(update.target, index)) return;
            const field = update.fields[0];
            if (!usable(field.name)) return;
            const expr = self.parse(Parser, field.expression_str orelse return) orelse return;
            defer expr.deinit(self.alloc);
            const rem = switch (expr.node) { .builtin_call => |b| b, else => return };
            if (!eq(rem.name, "rem") or rem.args.len != 2) return;
            const op = switch (shared.ungroup(rem.args[0]).node) { .binary => |b| b, else => return };
            const flipped = op.op == .multiply and indexArg(op.left, index);
            const acc = shared.ungroup(if (flipped) op.right else op.left);
            const factor = if (flipped) op.left else op.right;
            if (acc.node != .field_access) return;
            const cell = acc.node.field_access;
            if (!shared.ident(cell.object, update.target) or !eq(cell.field, field.name)) return;
            // Amortize the join over at least two full groups of 16.
            if (op.op == .multiply and bounds.hi - bounds.lo >= 32 and indexArg(factor, index)) {
                const modulus = shared.number(rem.args[1]) orelse return;
                return self.modularProduct(bounds, template, update.target, field.name, modulus);
            }

            // x <- rem(x + k, i) with i increasing by one. After n additions
            // without a reduction, x + n*k < i+n-1, or n*(k-1) <= i-x-2.
            // The last inequality implies every earlier one for k >= 2.
            // Only skip a sole assignment to that same field. Leave reductions,
            // negative inputs and possible overflows to the original each arm.
            if (bounds.lo == 0 or op.op != .add or !indexArg(rem.args[1], index)) return;
            const k = shared.number(op.right) orelse return;
            if (k < 2 or k >= bounds.hi) return;

            // The span ends below the final u32 divisor. Neither its
            // product nor its sum can overflow i64. Check before subtracting.
            template.* = try std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\var __koru_skip_i: usize = {d};
                \\while (__koru_skip_i < {d}) {{
                \\    const __koru_skip_x = {s}.{s};
                \\    if (@TypeOf(__koru_skip_x) == i64) {{
                \\        const __koru_skip_d: i64 = @intCast(__koru_skip_i);
                \\        if (__koru_skip_x >= 0 and __koru_skip_x < __koru_skip_d - {d}) {{
                \\            const __koru_skip_n = @min(@divTrunc(__koru_skip_d - __koru_skip_x - 2, {d}), {d} - __koru_skip_d);
                \\            {s}.{s} = __koru_skip_x + __koru_skip_n * {d};
                \\            __koru_skip_i += @intCast(__koru_skip_n);
                \\            continue;
                \\        }}
                \\    }}
                \\    __koru_inline_scoped_0(__koru_skip_i);
                \\    __koru_skip_i += 1;
                \\}}
                \\}}
                \\__koru_continue_1
            , .{ bounds.lo, bounds.hi, update.target, field.name, k, k - 1, bounds.hi, update.target, field.name, k });
        }

        const Rem = struct { value: *const Expr, divisor: i64 };

        fn literalRem(e: *const Expr) ?Rem {
            const node = shared.ungroup(e).node;
            if (node != .builtin_call) return null;
            const b = node.builtin_call;
            if (!eq(b.name, "rem") or b.args.len != 2) return null;
            return .{ .value = shared.ungroup(b.args[0]), .divisor = shared.number(b.args[1]) orelse return null };
        }

        // Evaluate only closed, bounded string classifications. No call into
        // user code, even for a key that the runtime stream never visits.
        fn unary(def: Definition, input: Text, output: Text) ?Text {
            const f = def.flow orelse return null;
            const fields = def.decl.input.fields;
            if (fields.len != 1 or f.is_threaded_dirty or f.is_impl or f.super_shape != null or !f.is_pure or
                !eq(def.decl.return_type orelse return null, output)) return null;
            const a = fields[0];
            if (!eq(a.type, input) or a.module_path != null or a.phantom != null or
                a.type_annotations.len != 0 or !usable(a.name)) return null;
            return a.name;
        }

        fn selectString(def: Definition, key: usize) ?Text {
            const arg = unary(def, "i64", "string") orelse return null;
            const f = def.flow.?;
            var c = &f.body;
            var code = f.inline_body;
            for (0..16) |_| {
                if (returnedValue(c)) |raw| {
                    if (raw.len < 2 or raw.len > 258 or raw[0] != '"' or raw[raw.len - 1] != '"') return null;
                    const bytes = raw[1 .. raw.len - 1];
                    for (bytes) |b| if (!std.ascii.isPrint(b) or b == '"' or b == '\\' or b == '{' or b == '}') return null;
                    return bytes;
                }
                const cond = binaryChoice(c, code) orelse return null;
                const b = switch (cond.node) { .binary => |v| v, else => return null };
                if (b.op != .equal or !shared.ident(b.left, arg)) return null;
                const k = shared.number(b.right) orelse return null;
                c = &c.continuations[if (k == key) @as(usize, 0) else 1];
                code = null;
            }
            return null;
        }

        const Metric = struct {
            name: Text,
            value: u8,
        };

        // Accept a length, a byte-sized constant or a previously proven
        // metric, combined by checked addition and multiplication.
        fn scoreValue(e: *const Expr, arg: Text, len: usize, metrics: []const Metric) ?u8 {
            switch (shared.ungroup(e).node) {
                .binary => |b| {
                    const x = scoreValue(b.left, arg, len, metrics) orelse return null;
                    const y = scoreValue(b.right, arg, len, metrics) orelse return null;
                    return switch (b.op) {
                        .add => std.math.add(u8, x, y) catch null,
                        .multiply => std.math.mul(u8, x, y) catch null,
                        else => null,
                    };
                },
                .identifier => |id| for (metrics) |m| {
                    if (eq(m.name, id)) return m.value;
                },
                .literal => return std.math.cast(u8, shared.number(e) orelse return null),
                .builtin_call => |cast| {
                    if (!eq(cast.name, "as") or cast.args.len != 2 or !shared.ident(cast.args[0], "i64") or
                        cast.args[1].node != .builtin_call) return null;
                    const inner = cast.args[1].node.builtin_call;
                    if (!eq(inner.name, "intCast") or inner.args.len != 1 or inner.args[0].node != .field_access) return null;
                    const field = inner.args[0].node.field_access;
                    if (eq(field.field, "len") and shared.ident(field.object, arg)) return std.math.cast(u8, len);
                },
                else => {},
            }
            return null;
        }

        // Recognize the standard lowered capture: zero seed, a single
        // max(bool) write per byte, then the unchanged after-read.
        fn containsByte(self: Self, comptime Parser: type, f: *const ast.Flow, arg: Text) ?u8 {
            const cap = call(&f.body) orelse return null;
            if (!named(cap, "std.control", "capture") or cap.args.len != 1 or cap.marks.len != 2 or
                cap.inline_body != null or f.inline_body != null or f.preamble_code == null) return null;
            const arms = f.body.continuations;
            if (arms.len != 3 or (arms[0].node orelse return null) != .terminal or arms[0].continuations.len != 0 or !eq(arms[0].branch, "captured")) return null;
            const loop = call(&arms[1]) orelse return null;
            const body = arms[1].continuations;
            if (!named(loop, "std.control", "for") or loop.args.len != 1 or !eq(loop.args[0].value, arg) or
                loop.marks.len != 0 or body.len != 2 or !eq(body[0].branch, "each") or !eq(body[1].branch, "done") or
                (body[1].node orelse return null) != .terminal or body[1].continuations.len != 0 or !clean(&body[0]) or body[0].continuations.len != 0) return null;
            const item = body[0].binding orelse return null;
            const update = switch (body[0].node orelse return null) { .assignment => |a| a, else => return null };
            if (update.fields.len != 1 or !usable(update.target) or !usable(item)) return null;
            const field = update.fields[0];
            if (!usable(field.name)) return null;
            var buf: [512]u8 = undefined;
            const seed = std.fmt.bufPrint(&buf, "{s}: 0[i64]", .{field.name}) catch return null;
            if (!eq(cap.args[0].value, seed)) return null;
            const code = loop.inline_body orelse return null;
            if (!originalFor(code, arg)) return null;
            const bind = switch (arms[2].node orelse return null) { .inline_code => |s| s, else => return null };
            const ret = returnedValue(next(&arms[2]) orelse return null) orelse return null;
            const alias = std.mem.sliceTo(ret, '.');
            if (!usable(alias) or !eq(ret, std.fmt.bufPrint(&buf, "{s}.{s}", .{ alias, field.name }) catch return null) or
                !eq(bind, std.fmt.bufPrint(&buf, "const {s} = {s};", .{ alias, update.target }) catch return null)) return null;
            const root = self.parse(Parser, field.expression_str orelse return null) orelse return null;
            defer root.deinit(self.alloc);
            const fold = switch (root.node) { .builtin_call => |v| v, else => return null };
            if (!eq(fold.name, "max") or fold.args.len != 2 or fold.args[0].node != .field_access or fold.args[1].node != .builtin_call) return null;
            const prev = fold.args[0].node.field_access;
            const flag = fold.args[1].node.builtin_call;
            if (!shared.ident(prev.object, update.target) or !eq(prev.field, field.name) or !eq(flag.name, "intFromBool") or
                flag.args.len != 1 or flag.args[0].node != .binary) return null;
            const test_byte = flag.args[0].node.binary;
            if (test_byte.op != .equal or !shared.ident(test_byte.left, item)) return null;
            return std.math.cast(u8, shared.number(test_byte.right) orelse return null);
        }

        fn metricValue(self: Self, comptime Parser: type, invocation: *const Call, bytes: Text) ?u8 {
            const def = self.resolveLocal(invocation.path, true) orelse return null;
            const arg = unary(def, "string", "i64") orelse return null;
            if (!matchesArgs(invocation, def)) return null;
            const f = def.flow.?;
            if (f.preamble_code != null) {
                const needle = self.containsByte(Parser, f, arg) orelse return null;
                return @intFromBool(std.mem.indexOfScalar(u8, bytes, needle) != null);
            }
            const cond = binaryChoice(&f.body, f.inline_body) orelse return null;
            if (cond.node != .binary or cond.node.binary.op != .equal or cond.node.binary.left.node != .array_index) return null;
            const index = cond.node.binary.left.node.array_index;
            const pos = shared.number(index.index) orelse return null;
            if (!shared.ident(index.object, arg) or pos < 0 or pos >= bytes.len) return null;
            const byte = std.math.cast(u8, shared.number(cond.node.binary.right) orelse return null) orelse return null;
            if (!returns(&f.body.continuations[0], "1") or !returns(&f.body.continuations[1], "0")) return null;
            return @intFromBool(bytes[@intCast(pos)] == byte);
        }

        fn classify(self: Self, comptime Parser: type, def: Definition, bytes: Text) ?u8 {
            const arg = unary(def, "string", "i64") orelse return null;
            if (def.flow.?.inline_body != null) return null;
            var c = &def.flow.?.body;
            var metrics: [8]Metric = undefined;
            var count: usize = 0;
            while (plain(c)) |v| {
                const name = v.return_binding orelse return null;
                if (count == metrics.len or !usable(name) or eq(name, arg) or v.args.len != 1 or !eq(v.args[0].value, arg)) return null;
                for (metrics[0..count]) |m| if (eq(name, m.name)) return null;
                metrics[count] = .{ .name = name, .value = self.metricValue(Parser, v, bytes) orelse return null };
                count += 1;
                c = next(c) orelse return null;
            }
            const expr = self.parse(Parser, returnedValue(c) orelse return null) orelse return null;
            defer expr.deinit(self.alloc);
            return scoreValue(expr, arg, bytes.len, metrics[0..count]);
        }

        fn finiteScores(self: Self, comptime Parser: type, template: *?Text, limit: u32, p: Scale, seed: Text, size: u32,
            selector: Definition, consumer: *const Call, last: *const Cont, index: Text, word: Text) !bool {
            const base_limit = p.vectorBaseLimit(limit) orelse return false;
            const def = self.resolve(consumer.path) orelse return false;
            if (!matchesArgs(consumer, def)) return false;
            const result = consumer.return_binding orelse return false;
            const update = last.node.?.assignment;
            const target = update.target;
            if (update.fields.len != 1 or !usable(target) or eq(target, index) or eq(target, result) or eq(target, word)) return false;
            const field = update.fields[0];
            if (!usable(field.name)) return false;
            const expr = self.parse(Parser, field.expression_str orelse return false) orelse return false;
            defer expr.deinit(self.alloc);
            const sum = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return false };
            if (sum.op != .add or !shared.ident(sum.right, result) or sum.left.node != .field_access) return false;
            const cell = sum.left.node.field_access;
            if (!shared.ident(cell.object, target) or !eq(cell.field, field.name)) return false;

            var scores: [16]u8 = @splat(0);
            for (scores[0..size], 0..) |*score, k| {
                const bytes = selectString(selector, k) orelse return false;
                score.* = self.classify(Parser, def, bytes) orelse return false;
            }
            const bound = scoreBound(limit, &scores) orelse return false;
            var buf: std.ArrayList(u8) = .empty;
            errdefer buf.deinit(self.alloc);
            try buf.print(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\var __koru_mod_pos: usize = 0;
                \\const __koru_mod_base: i64 = {s};
                \\if (@TypeOf({s}.{s}) == i64 and {s}.{s} <= {d} and __koru_mod_base >= 0 and __koru_mod_base <= {d}) {{
                \\    const __koru_bytes = @Vector(16, u8);
                \\    const __koru_lookup: __koru_bytes = .{{
            , .{ seed, target, field.name, target, field.name, max - bound, base_limit });
            for (scores) |v| try buf.print(self.alloc, "{d},", .{v});
            try buf.appendSlice(self.alloc,
                \\};
                \\    var __koru_totals: @Vector(16, u32) = @splat(0);
                \\
            );
            try self.vectorBlocks(&buf, p, limit, size,
                \\const __koru_keys: __koru_bytes = @intCast(__koru_mod_values);
                \\        var __koru_scores: __koru_bytes = undefined;
                \\        if (comptime @import("builtin").cpu.arch == .aarch64 and @import("std").Target.aarch64.featureSetHas(@import("builtin").cpu.features, .neon)) {
                \\            __koru_scores = asm ("tbl.16b %[out], {%[table]}, %[index]"
                \\                : [out] "=w" (-> __koru_bytes),
                \\                : [table] "w" (__koru_lookup), [index] "w" (__koru_keys),
                \\            );
                \\        } else {
                \\            inline for (0..16) |__koru_j| __koru_scores[__koru_j] = __koru_lookup[@as(u4, @intCast(__koru_keys[__koru_j]))];
                \\        }
                \\        __koru_totals += @as(@Vector(16, u32), __koru_scores);
            );
            try buf.print(self.alloc,
                \\    {s}.{s} += @reduce(.Add, __koru_totals);
                \\}}
                \\for (__koru_mod_pos..{d}) |__koru_mod_i| {{
                \\    __koru_inline_scoped_0(__koru_mod_i);
                \\}}
                \\}}
                \\__koru_continue_1
            , .{ target, field.name, limit });
            template.* = try buf.toOwnedSlice(self.alloc);
            return true;
        }

        // A key computed inline from (base + index) by two modular scales.
        // Only advance the key. The two calls and the capture update run in
        // their original order and can still depend on the current index.
        fn vectorKeys(self: Self, comptime Parser: type, c: *const Cont, template: *?Text, limit: u32, each: *const Cont, index: Text, first: *const Call) !void {
            const key = literalRem(first.args[0].parsed_expression orelse return) orelse return;
            if (key.divisor < 2 or key.divisor > 8) return;
            const outer = literalRem(key.value) orelse return;
            if (outer.value.node != .binary or outer.value.node.binary.op != .multiply) return;
            const mul = outer.value.node.binary;
            const inner = literalRem(mul.left) orelse return;
            if (inner.divisor != outer.divisor or inner.value.node != .binary) return;
            const product = inner.value.node.binary;
            const factor = shared.number(mul.right) orelse return;
            if (product.op != .multiply or (shared.number(product.right) orelse return) != factor) return;
            const p = Scale.square(factor, inner.divisor) orelse return;
            const lhs = shared.ungroup(product.left);
            if (lhs.node != .binary or lhs.node.binary.op != .add or !indexArg(lhs.node.binary.right, index)) return;
            const base = shared.ungroup(lhs.node.binary.left);
            if (base.node != .field_access) return;
            const access = base.node.field_access;
            if (access.object.node != .identifier) return;
            const root = access.object.node.identifier;
            if (!usable(root) or !usable(access.field) or eq(root, index)) return;

            const second = next(each) orelse return;
            const consumer = plain(second) orelse return;
            if (consumer.args.len != 1 or !eq(consumer.args[0].value, first.return_binding orelse return)) return;
            const last = next(second) orelse return;
            if (last.continuations.len != 0 or last.node == null or last.node.? != .assignment or
                eq(last.node.?.assignment.target, root)) return;
            const def = self.resolve(first.path) orelse return;
            if (!matchesArgs(first, def) or !eq(def.decl.input.fields[0].type, "i64")) return;

            // Exclude indirect reads. A value field outside the updated
            // capture stays fixed. Other types use the original scalar arm.
            const seed = try std.fmt.allocPrint(self.alloc,
                "if (@typeInfo(@TypeOf({s})) == .@\"struct\" and @TypeOf({s}.{s}) == i64) {s}.{s} else -1",
                .{ root, root, access.field, root, access.field });
            defer self.alloc.free(seed);
            if (try self.finiteScores(Parser, template, limit, p, seed, @intCast(key.divisor), def, consumer, last, index, first.return_binding.?)) return;
            var lane = each.*;
            const args = try self.alloc.dupe(ast.Arg, first.args);
            args[0].value = try std.fmt.allocPrint(self.alloc, "@rem(@as(i64, __koru_mod_values[__koru_grid_lane]), {d})", .{key.divisor});
            args[0].parsed_expression = self.parse(Parser, args[0].value) orelse return;
            lane.node.?.invocation.args = args;
            try self.vectorLoop(c, template, limit, p, seed, @intCast(key.divisor), lane);
        }

        // A previous pass may have replaced an if while retaining its AST.
        fn originalIf(code: Text, condition: Text) bool {
            const prefix = "//@koru:inline_stmt\n\n    if (";
            const suffix = ") {\n        __koru_continue_0\n    } else {\n        __koru_continue_1\n    }";
            return code.len == prefix.len + condition.len + suffix.len and
                std.mem.startsWith(u8, code, prefix) and std.mem.endsWith(u8, code, suffix) and
                eq(code[prefix.len..][0..condition.len], condition);
        }

        // The caller must check how the else arm uses its call result.
        const Decision = struct { condition: *const Expr, fallback: *const Call, result: Text };

        fn binaryChoice(c: *const Cont, template: ?Text) ?*const Expr {
            const cond = call(c) orelse return null;
            if (!named(cond, "std.control", "if") or cond.args.len != 1 or cond.return_binding != null or cond.marks.len != 0) return null;
            if (!originalIf(template orelse cond.inline_body orelse return null, cond.args[0].value)) return null;
            const arms = c.continuations;
            if (arms.len != 2 or !eq(arms[0].branch, "then") or !eq(arms[1].branch, "else")) return null;
            return shared.ungroup(cond.args[0].parsed_expression orelse return null);
        }

        fn countedStep(self: Self, comptime Parser: type, def: Definition, arm: *const Cont) ?*const Expr {
            const recur = plain(arm) orelse return null;
            if (!shared.same(&recur.path, &def.decl.path) or !matchesArgs(recur, def)) return null;
            const v = recur.return_binding orelse return null;
            if (!usable(v) or eq(v, def.decl.input.fields[0].name)) return null;
            const ret = returnedValue(next(arm) orelse return null) orelse return null;
            const expr = self.parse(Parser, ret) orelse return null;
            defer expr.deinit(self.alloc);
            const sum = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return null };
            if (sum.op != .add or shared.number(sum.left) != 1 or !shared.ident(sum.right, v)) return null;
            return shared.ungroup(recur.args[0].parsed_expression orelse return null);
        }

        // A positive even state cannot be the terminal 1. Every skipped
        // state contributes exactly one and nothing else. A terminating
        // path never repeats a state, so its count fits in positive i64.
        fn compressHalvings(self: Self, comptime Parser: type, flow: *ast.Flow) !void {
            const path = flow.impl_of orelse return;
            const stop = binaryChoice(&flow.body, flow.inline_body) orelse return;
            if (stop.node != .binary or stop.node.binary.op != .equal or shared.number(stop.node.binary.right) != 1) return;
            if (!returns(&flow.body.continuations[0], "0")) return;
            const branch = &flow.body.continuations[1];
            const parity = binaryChoice(branch, null) orelse return;
            if (parity.node != .binary or parity.node.binary.op != .equal or shared.number(parity.node.binary.right) != 0) return;
            const rem = literalRem(parity.node.binary.left) orelse return;
            const def = self.resolve(path) orelse return;
            if (def.flow != flow or flow.is_impl or flow.is_threaded_dirty or flow.super_shape != null or !flow.is_pure or
                def.decl.input.fields.len != 1 or !scalar(def.decl) or def.decl.input.fields[0].type_annotations.len != 0) return;
            const n = def.decl.input.fields[0].name;
            if (!shared.ident(stop.node.binary.left, n) or rem.divisor != 2 or !shared.ident(rem.value, n)) return;
            for ([_]*const Cont{ &flow.body, &flow.body.continuations[0], branch, &branch.continuations[0], &branch.continuations[1] }) |c| {
                if (c.binding != null or c.binding_marks.len != 0 or c.kind != .terminal or c.condition_expr != null or c.is_transformed_subtree) return;
            }
            const even = self.countedStep(Parser, def, &branch.continuations[0]) orelse return;
            const div = truncDivision(even) orelse return;
            if (!shared.ident(div[0], n) or shared.number(div[1]) != 2) return;
            const odd = self.countedStep(Parser, def, &branch.continuations[1]) orelse return;
            const add = switch (odd.node) { .binary => |b| b, else => return };
            if (add.op != .add) return;
            const mul = switch (shared.ungroup(add.left).node) { .binary => |b| b, else => return };
            if (mul.op != .multiply or !shared.ident(mul.right, n)) return;
            const factor = shared.number(mul.left) orelse return;
            const offset = shared.number(add.right) orelse return;
            const limit = affineLimit(factor, offset) orelse return;

            // Retain the unmodified control flow for nonpositive inputs or
            // if the next multiply/add would overflow. Never shift by 64.
            const original = flow.inline_body orelse flow.body.node.?.invocation.inline_body.?;
            flow.inline_body = try std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\var __koru_state: i64 = {s};
                \\var __koru_steps: i64 = 0;
                \\while (__koru_state > 0) {{
                \\    const __koru_halvings: u6 = @intCast(@ctz(__koru_state));
                \\    __koru_state >>= __koru_halvings;
                \\    __koru_steps += __koru_halvings;
                \\    if (__koru_state == 1) return __koru_steps;
                \\    if (__koru_state > {d}) break;
                \\    __koru_state = {d} * __koru_state + {d};
                \\    __koru_steps += 1;
                \\}}
                \\}}
                \\{s}
            , .{ n, limit, factor, offset, original["//@koru:inline_stmt\n".len..] });
        }

        fn scalarDecision(def: Definition, base: Text) ?Decision {
            const f = def.flow orelse return null;
            if (!scalar(def.decl) or f.is_threaded_dirty or f.super_shape != null or !f.is_pure) return null;
            const condition = binaryChoice(&f.body, f.inline_body) orelse return null;
            const arms = f.body.continuations;
            if (!returns(&arms[0], base)) return null;
            const fallback = plain(&arms[1]) orelse return null;
            return .{
                .condition = condition,
                .fallback = fallback,
                .result = returnedValue(next(&arms[1]) orelse return null) orelse return null,
            };
        }

        fn forwardedDecision(def: Definition, base: Text) ?Decision {
            const decision = scalarDecision(def, base) orelse return null;
            if (!eq(decision.result, decision.fallback.return_binding orelse return null)) return null;
            return decision;
        }

        fn truncDivision(e: *const Expr) ?[]const *const Expr {
            const node = shared.ungroup(e).node;
            if (node != .builtin_call) return null;
            const op = node.builtin_call;
            if (!eq(op.name, "divTrunc") or op.args.len != 2) return null;
            return op.args;
        }

        fn newtonStep(e: *const Expr, n: Text, x: Text) bool {
            const half = truncDivision(e) orelse return false;
            if (shared.number(half[1]) != 2) return false;
            const sum = switch (shared.ungroup(half[0]).node) { .binary => |b| b, else => return false };
            if (sum.op != .add or !shared.ident(sum.left, x)) return false;
            const quotient = truncDivision(sum.right) orelse return false;
            return shared.ident(quotient[0], n) and shared.ident(quotient[1], x);
        }

        // Starting at n >= 2, each step above floor(sqrt(n)) decreases x
        // without going below the root. At the root the next step is >= x.
        // For u32 inputs even x + n/x fits i64 throughout.
        fn floorRoot(self: Self, def: Definition) bool {
            const arg = def.decl.input.fields[0].name;
            const wrapper = forwardedDecision(def, arg) orelse return false;
            const test_n = switch (wrapper.condition.node) { .binary => |b| b, else => return false };
            if (test_n.op != .less or !shared.ident(test_n.left, arg) or shared.number(test_n.right) != 2) return false;
            const start = wrapper.fallback;
            if (start.args.len != 2 or !eq(start.args[0].value, arg) or !eq(start.args[1].value, arg)) return false;
            const iter = self.resolve(start.path) orelse return false;
            if (!matchesArgs(start, iter)) return false;
            const n = iter.decl.input.fields[0].name;
            const x = iter.decl.input.fields[1].name;
            const step = forwardedDecision(iter, x) orelse return false;
            const stop = switch (step.condition.node) { .binary => |b| b, else => return false };
            if (stop.op != .greater_equal or !shared.ident(stop.right, x) or !newtonStep(stop.left, n, x)) return false;
            const recur = step.fallback;
            return shared.same(&recur.path, &start.path) and matchesArgs(recur, iter) and
                eq(recur.args[0].value, n) and newtonStep(recur.args[1].parsed_expression orelse return false, n, x);
        }

        // Match f(n) = n < b ? n : n % b + f(n / b), in either addition
        // order. The three equal constants prove termination and the digit
        // identity. A call to a different function is not a recurrence.
        fn digitBase(self: Self, comptime Parser: type, def: Definition) ?u32 {
            const n = def.decl.input.fields[0].name;
            const decision = scalarDecision(def, n) orelse return null;
            const cond = switch (decision.condition.node) { .binary => |b| b, else => return null };
            if (cond.op != .less or !shared.ident(cond.left, n)) return null;
            const base = shared.number(cond.right) orelse return null;
            if (base < 2 or base > std.math.maxInt(u32)) return null;
            const recur = decision.fallback;
            if (!shared.same(&recur.path, &def.decl.path) or !matchesArgs(recur, def)) return null;
            const div = truncDivision(recur.args[0].parsed_expression orelse return null) orelse return null;
            if (!shared.ident(div[0], n) or shared.number(div[1]) != base) return null;
            const v = recur.return_binding orelse return null;
            if (!usable(v) or eq(n, v)) return null;
            const expr = self.parse(Parser, decision.result) orelse return null;
            defer expr.deinit(self.alloc);
            const sum = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return null };
            if (sum.op != .add) return null;
            const digit = if (shared.ident(sum.left, v)) sum.right else if (shared.ident(sum.right, v)) sum.left else return null;
            const rem = literalRem(digit) orelse return null;
            if (rem.divisor != base or !shared.ident(rem.value, n)) return null;
            return @intCast(base);
        }

        fn readsField(e: *const Expr, target: Text, field: Text) bool {
            const node = shared.ungroup(e).node;
            return node == .field_access and shared.ident(node.field_access.object, target) and eq(node.field_access.field, field);
        }

        fn originalFor(code: Text, arg: Text) bool {
            var buf: [512]u8 = undefined;
            const prefix = std.fmt.bufPrint(&buf, "//@koru:inline_stmt\n\n    for ({s}) |__koru_item", .{arg}) catch return false;
            if (!std.mem.startsWith(u8, code, prefix)) return false;
            const site = std.mem.sliceTo(code[prefix.len..], '|');
            _ = std.fmt.parseInt(u32, site, 10) catch return false;
            const suffix = std.fmt.bufPrint(&buf, "| {{\n        __koru_inline_scoped_0(__koru_item{s});\n        \n    }}\n    __koru_continue_1", .{site}) catch return false;
            return eq(code[prefix.len + site.len ..], suffix);
        }

        // At each delimiter the entire open run transfers to total. Earlier
        // boundaries therefore matter only through their count. The last
        // boundary separates the completed prefix from the still-open run.
        fn segmentLoop(self: Self, comptime Parser: type, loop: *const Call, each: *const Cont, item: Text, template: *?Text) !void {
            if (loop.args.len != 1 or loop.return_binding != null or loop.marks.len != 0 or !usable(item)) return;
            const input = loop.args[0].value;
            const code = template.* orelse return;
            if (!usable(input) or !originalFor(code, input)) return;
            const cond = binaryChoice(each, null) orelse return;
            const cmp = switch (cond.node) { .binary => |b| b, else => return };
            const reset: usize = switch (cmp.op) { .equal => 0, .not_equal => 1, else => return };
            if (!shared.ident(cmp.left, item)) return;
            const delimiter = std.math.cast(u8, shared.number(cmp.right) orelse return) orelse return;
            for (each.continuations) |*arm| {
                if (!clean(arm) or arm.binding != null or arm.continuations.len != 0 or
                    arm.node == null or arm.node.? != .assignment) return;
            }
            const flush = each.continuations[reset].node.?.assignment;
            const advance = &each.continuations[1 - reset];
            const fields = advance.node.?.assignment.fields;
            const target = flush.target;
            if (fields.len != 1 or !usable(target) or eq(target, input) or eq(target, item)) return;
            const counter = fields[0].name;
            const step = self.turnStep(Parser, advance, target, counter, true) orelse return;
            const total = segmentTotal(flush.fields, counter) orelse return;
            if (!usable(counter) or !usable(total.name)) return;
            const expr = self.parse(Parser, total.expression_str orelse return) orelse return;
            defer expr.deinit(self.alloc);
            const sum = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return };
            if (sum.op != .add or !readsField(sum.left, target, total.name) or !readsField(sum.right, target, counter)) return;

            // A nonnegative open run and positive step make the bound cover
            // every original addition. Keep done (and any trailing chain)
            // outside both paths. Preserve the exact scalar body on refusal.
            const original = code["//@koru:inline_stmt\n".len .. code.len - "__koru_continue_1".len];
            template.* = try std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\const __koru_segment_ok = @TypeOf({0s}) == []const u8 and @TypeOf({1s}.{2s}) == i64 and @TypeOf({1s}.{3s}) == i64;
                \\const __koru_segment_fast = if (__koru_segment_ok) blk: {{
                \\    const __koru_bytes = {0s};
                \\    const __koru_len = __koru_bytes.len;
                \\    const __koru_limit = @as(i128, {1s}.{2s}) + @as(i128, __koru_len) * {4d};
                \\    if (__koru_len < 32 or {1s}.{2s} < 0 or __koru_limit > {5d} or
                \\        __koru_limit + {1s}.{3s} > {5d}) break :blk false;
                \\    const __koru_block = @Vector(16, u8);
                \\    const __koru_sep: __koru_block = @splat({6d});
                \\    var __koru_end = __koru_len;
                \\    while (__koru_end >= 16) : (__koru_end -= 16) {{
                \\        const __koru_chunk: __koru_block = __koru_bytes[__koru_end - 16..][0..16].*;
                \\        if (@reduce(.Or, __koru_chunk == __koru_sep)) break;
                \\    }}
                \\    while (__koru_end != 0 and __koru_bytes[__koru_end - 1] != {6d}) __koru_end -= 1;
                \\    var __koru_count: usize = 0;
                \\    var __koru_pos: usize = 0;
                \\    while (__koru_end - __koru_pos >= 16) : (__koru_pos += 16) {{
                \\        const __koru_chunk: __koru_block = __koru_bytes[__koru_pos..][0..16].*;
                \\        __koru_count += @reduce(.Add, @select(u8, __koru_chunk != __koru_sep, @as(__koru_block, @splat(1)), @as(__koru_block, @splat(0))));
                \\    }}
                \\    for (__koru_bytes[__koru_pos..__koru_end]) |__koru_ch| __koru_count += @intFromBool(__koru_ch != {6d});
                \\    if (__koru_end != 0) {{
                \\        {1s}.{3s} += {1s}.{2s} + @as(i64, @intCast(__koru_count)) * {4d};
                \\        {1s}.{2s} = 0;
                \\    }}
                \\    {1s}.{2s} += @as(i64, @intCast(__koru_len - __koru_end)) * {4d};
                \\    break :blk true;
                \\}} else false;
                \\if (!__koru_segment_fast) {{
                \\{7s}
                \\}}
                \\}}
                \\__koru_continue_1
            , .{ input, target, counter, total.name, step, max, delimiter, original });
        }

        fn rangeSum(self: Self, comptime Parser: type, each: *const Cont, index: Text, bounds: Bounds, template: *?Text) !void {
            if (bounds.hi <= bounds.lo) return;
            const map = plain(each) orelse return;
            if (map.args.len != 1 or !indexArg(map.args[0].parsed_expression orelse return, index)) return;
            const result = map.return_binding orelse return;
            const tail = next(each) orelse return;
            if (tail.continuations.len != 0 or tail.node == null or tail.node.? != .assignment) return;
            const update = tail.node.?.assignment;
            if (update.fields.len != 1 or !usable(update.target) or eq(update.target, index) or eq(update.target, result)) return;
            const field = update.fields[0];
            if (!usable(field.name)) return;
            const expr = self.parse(Parser, field.expression_str orelse return) orelse return;
            defer expr.deinit(self.alloc);
            const sum = switch (shared.ungroup(expr).node) { .binary => |b| b, else => return };
            if (sum.op != .add or !shared.ident(sum.right, result) or sum.left.node != .field_access) return;
            const cell = sum.left.node.field_access;
            if (!shared.ident(cell.object, update.target) or !eq(cell.field, field.name)) return;
            const def = self.resolve(map.path) orelse return;
            if (!matchesArgs(map, def)) return;
            const delta: i64, const label: Text = if (self.floorRoot(def))
                .{ rootPrefix(bounds.hi) - rootPrefix(bounds.lo), "root" }
            else if (self.digitBase(Parser, def)) |base|
                .{ digitPrefix(bounds.hi, base) - digitPrefix(bounds.lo, base), "digit" }
            else
                return;

            // Nonnegative contributions make the last partial sum the
            // largest. Preserve the original additions on possible overflow.
            template.* = try std.fmt.allocPrint(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\const __koru_{s}_sum: i64 = {d};
                \\if (@TypeOf({s}.{s}) == i64 and {s}.{s} <= {d}) {{
                \\    {s}.{s} += __koru_{s}_sum;
                \\}} else {{
                \\    for ({d}..{d}) |__koru_range_i| {{
                \\        __koru_inline_scoped_0(__koru_range_i);
                \\    }}
                \\}}
                \\}}
                \\__koru_continue_1
            , .{ label, delta, update.target, field.name, update.target, field.name, max - delta, update.target, field.name, label, bounds.lo, bounds.hi });
        }

        fn reduceRange(self: Self, comptime Parser: type, c: *const Cont, loop: *const Call, template: *?Text) !void {
            if (c.continuations.len < 2) return;
            // An anonymous pipeline tail runs once after done, never per lane.
            for (c.continuations[2..]) |tail| if (tail.branch.len != 0) return;
            const body = template.* orelse return;
            if (std.mem.indexOf(u8, body, "__koru_inline_scoped_0(") == null or
                std.mem.indexOf(u8, body, "break") != null or std.mem.indexOf(u8, body, "__koru_par_") != null) return;
            const each = &c.continuations[0];
            if (each.kind != .effect or !eq(each.branch, "each") or !eq(c.continuations[1].branch, "done")) return;
            const index = each.binding orelse return;
            const bounds = literalRange(loop) orelse return self.segmentLoop(Parser, loop, each, index, template);
            if (each.continuations.len == 2) return self.thresholdLoop(Parser, each, index, bounds, template);
            if (each.node != null and each.node.? == .assignment)
                return self.reduceRemainder(Parser, each, index, bounds, template);
            if (each.continuations.len == 1 and each.continuations[0].node != null and
                each.continuations[0].node.? == .assignment)
                return self.rangeSum(Parser, each, index, bounds, template);
            if (bounds.lo != 0) return;

            // Vectorize the producer only. The lane continuation still calls the
            // original consumer in index order, including any bounds traps.
            // The original each arm handles both the remainder and unsafe bases.
            const limit = bounds.hi;
            if (limit < 16) return;
            const mix = plain(each) orelse return;
            if (mix.args.len == 1)
                return self.vectorKeys(Parser, c, template, limit, each, index, mix);
            if (mix.args.len != 2 or !invariantBase(mix.args[0], index) or
                !indexArg(mix.args[1].parsed_expression orelse return, index)) return;
            const store = next(each) orelse return;
            const write = plain(store) orelse return;
            if (store.continuations.len != 0 or write.path.segments.len != 1 or
                !std.mem.startsWith(u8, write.path.segments[0], "__grid_write_") or
                write.args.len != 2 or !eq(write.args[0].name, "__koru_gwx0") or !eq(write.args[1].name, "__koru_gwv0")) return;
            const suffix = try std.fmt.allocPrint(self.alloc, ".__koru_wide(@as(usize, @intCast({s})))", .{index});
            defer self.alloc.free(suffix);
            const addr = write.args[0].value;
            if (!std.mem.startsWith(u8, addr, "main_module.__KoruGridT_") or !std.mem.endsWith(u8, addr, suffix)) return;
            const expr = self.parse(Parser, write.args[1].value) orelse return;
            defer expr.deinit(self.alloc);
            if (expr.node != .builtin_call) return;
            const rem = expr.node.builtin_call;
            if (!eq(rem.name, "rem") or rem.args.len != 2 or !shared.ident(rem.args[0], mix.return_binding orelse return)) return;
            const divisor = shared.number(rem.args[1]) orelse return;
            if (divisor <= 0 or divisor > std.math.maxInt(u32)) return;
            const def = self.resolve(mix.path) orelse return;
            if (!matchesArgs(mix, def)) return;
            const p = (self.composition(Parser, def) orelse return).scale;
            var lane = each.*;
            lane.node = store.node;
            lane.continuations = &.{};
            const args = try self.alloc.dupe(ast.Arg, write.args);
            args[1].value = "@as(i64, __koru_mod_values[__koru_grid_lane])";
            args[1].parsed_expression = null;
            lane.node.?.invocation.args = args;
            try self.vectorLoop(c, template, limit, p, mix.args[0].value, @intCast(divisor), lane);
        }

        fn vectorLoop(self: Self, c: *const Cont, template: *?Text, limit: u32, p: Scale, seed: Text, divisor: u32, lane: Cont) !void {
            const base_limit = p.vectorBaseLimit(limit) orelse return;

            var buf: std.ArrayList(u8) = .empty;
            try buf.print(self.alloc,
                \\//@koru:inline_stmt
                \\{{
                \\var __koru_mod_pos: usize = 0;
                \\const __koru_mod_base: i64 = {s};
                \\if (__koru_mod_base >= 0 and __koru_mod_base <= {d}) {{
                \\
            , .{ seed, base_limit });
            try self.vectorBlocks(&buf, p, limit, divisor,
                \\inline for (0..16) |__koru_grid_lane| {
                \\            __koru_inline_scoped_2(__koru_mod_pos + __koru_grid_lane);
                \\        }
            );
            try buf.print(self.alloc,
                \\}}
                \\for (__koru_mod_pos..{d}) |__koru_mod_i| {{
                \\    __koru_inline_scoped_0(__koru_mod_i);
                \\}}
                \\}}
                \\__koru_continue_1
            , .{limit});
            const arms = try self.alloc.alloc(Cont, c.continuations.len + 1);
            @memcpy(arms[0..2], c.continuations[0..2]);
            @memcpy(arms[3..], c.continuations[2..]);
            arms[2] = lane;
            template.* = try buf.toOwnedSlice(self.alloc);
            @constCast(c).continuations = arms;
        }

        fn histogram(self: Self, comptime Parser: type, arm: *const Cont) !void {
            const map = arm.binding orelse return;
            const loop = call(arm) orelse return;
            if (!named(loop, "std.control", "for") or arm.continuations.len != 2 or loop.inline_body == null) return;
            const limit: i64 = rangeLimit(loop) orelse return;
            if (limit == 0) return;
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
            const offset = bins[0].weight.?;
            const stride = bins[1].weight.? - offset;
            const affine = for (bins, 0..) |bin, i| {
                if (bin.weight.? != offset + @as(i128, stride) * i) break false;
            } else true;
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
                \\
            , .{ src.base, upper - (limit - 1), limit, full });
            if (affine and src.scale != null) {
                try self.vectorHistogram(&buf, src.scale.?, src.size, limit, offset, stride);
            }
            try buf.print(self.alloc,
                \\for (__koru_hist_pos..{d}) |__koru_hist_i| {{
                \\    const __koru_hist_x: u64 = @as(u64, @bitCast(__koru_hist_base)) + __koru_hist_i;
                \\
            , .{ limit });
            if (src.scale) |p| {
                try buf.print(self.alloc, "    const __koru_hist_y = (__koru_hist_x * {d}) % {d};\n", .{ p.factor * p.factor, p.modulus });
            } else try buf.appendSlice(self.alloc, "    const __koru_hist_y = __koru_hist_x;\n");
            try buf.print(self.alloc, "    const __koru_hist_slot = __koru_hist_y % {d};\n", .{src.size});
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
                    if (calls != 0 or !originalIf(code, v.args[0].value)) return error.Unsupported;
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

        fn visit(self: Self, comptime Parser: type, c: *const Cont, root: ?*ast.Flow) void {
            if (call(c)) |loop| {
                if (named(loop, "std.control", "for")) {
                    const template = if (root != null and root.?.inline_body != null)
                        &root.?.inline_body
                    else
                        &@constCast(loop).inline_body;
                    self.reduceRange(Parser, c, loop, template) catch {};
                }
            }
            if (mapCall(c, "new", 0) != null) {
                for (c.continuations) |*arm| {
                    if (eq(arm.branch, "map")) self.histogram(Parser, arm) catch {};
                }
            }
            for (c.continuations) |*child| self.visit(Parser, child, null);
        }

        pub fn run(program: *const ast.Program, alloc: std.mem.Allocator, comptime Parser: type) void {
            if (std.posix.getenv("KORU_COLLAPSE_OFF") != null) return;
            const self = Self{ .items = program.items, .alloc = alloc };
            for (self.items) |item| if (item == .event_tap) return;
            for (self.items) |*item| {
                if (item.* == .flow) self.visit(Parser, &item.flow.body, @constCast(&item.flow));
            }
            for (@constCast(self.items)) |*item| {
                if (item.* != .flow) continue;
                self.compose(Parser, &item.flow);
                self.compressHalvings(Parser, &item.flow) catch {};
                if (@import("root").CompilerEnv.hasFlag("release=fast") and !@import("root").CompilerEnv.hasFlag("debug"))
                    self.memoize(Parser, &item.flow) catch {};
            }
        }
    };
}
