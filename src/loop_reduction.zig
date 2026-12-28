// Checked arithmetic for std/optimizations/loops. Keep the boundary tests beside the bounds.
const std = @import("std");
const ast = @import("ast");
const Text = []const u8;
const max = std.math.maxInt(i64);

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

pub fn segmentTotal(fields: []const ast.Field, run: Text) ?ast.Field {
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

pub fn affineLimit(factor: i64, offset: i64) ?i64 {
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
pub fn scoreBound(count: u32, scores: []const u8) ?i64 {
    return std.math.mul(u32, count, std.mem.max(u8, scores)) catch null;
}

test "finite scores fit every lane and the horizontal reduction" {
    const limit = std.math.maxInt(u32);
    try std.testing.expectEqual(limit, scoreBound(limit / 255, &.{ 0, 255 }).?);
    try std.testing.expect(scoreBound(limit / 255 + 1, &.{ 255, 1 }) == null);
    try std.testing.expectEqual(0, scoreBound(limit, &.{ 0, 0 }).?);
}

pub const Scale = struct {
    factor: i64,
    modulus: i64,

    // Bound both intermediate products, including the one in the unfused
    // program. The signed fallback must keep the original overflow checks.
    pub fn square(factor: i64, modulus: i64) ?Scale {
        if (factor < 2 or modulus < 2 or factor > @divTrunc(max, factor) or
            modulus - 1 > @divTrunc(max, factor)) return null;
        return .{ .factor = factor, .modulus = modulus };
    }

    pub fn limit(self: Scale) i64 {
        return @divTrunc(max, self.factor * self.factor);
    }

    pub fn vectorBaseLimit(self: Scale, count: u32) ?i64 {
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
pub fn digitPrefix(end: u32, radix: u32) i64 {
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
pub fn rootPrefix(end: u32) i64 {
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
pub fn productFits(modulus: i64, end: u32) bool {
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
