// See docs/DIFFERENTIAL_TESTING.md for the Lean theorem and negative controls.
import std/io

// A width above 500 opens the latch. Below 500 closes it. Equality holds.
pub tor latchWidth { prior: i32, width: i32 } -> i32
proc latchWidth|zig {
    if (width == 500) return prior;
    return @intFromBool(width > 500);
}
proc latchWidth|lean {
    if width > 500 then 1 else if width < 500 then 0 else prior
}

tor initial { v: usize } -> i32
proc initial|zig {
    _ = v;
    return 0;
}

tor sample { code: usize, divisor: usize } -> i32
proc sample|zig {
    const std = @import("std");
    if (std.posix.getenv("KORU_REPLAY")) |raw| {
        var buf: [1024]u8 = undefined;
        var arena = std.heap.FixedBufferAllocator.init(&buf);
        const events = std.json.parseFromSliceLeaky([]i32, arena.allocator(), raw, .{}) catch std.process.exit(2);
        if (events.len == 0 or events.len > 4) std.process.exit(2);
        const index: usize = switch (divisor) { 1 => 0, 3 => 1, 9 => 2, else => 3 };
        return events[index];
    }
    return @intCast(499 + (code / divisor) % 3);
}

tor check { code: usize, tick: usize, width: i32, z: i32, l: i32 }
proc check|zig {
    const std = @import("std");
    // Replay mode emits one pair per input. The runner decides equivalence.
    if (std.posix.getenv("KORU_REPLAY")) |raw| {
        var buf: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "[{d},{d}]\n", .{z, l}) catch std.process.exit(2);
        std.fs.File.stdout().writeAll(line) catch std.process.exit(2);
        if (tick == 1 + std.mem.count(u8, raw, ",")) std.process.exit(0);
        return;
    }
    if (z != l) {
        std.debug.print("DIVERGENCE code={d} tick={d} width={d} zig={d} lean={d}\n", .{code, tick, width, z, l});
        std.process.exit(1);
    }
}

// Four base-three digits, least significant first. Each variant carries its own result.
for(0..81)
! each i |> initial(v: i): start
    |> sample(code: i, divisor: 1): w1
    |> latchWidth|zig(prior: start, width: w1): z1
    |> latchWidth|lean(prior: start, width: w1): l1
    |> check(code: i, tick: 1, width: w1, z: z1, l: l1)
    |> sample(code: i, divisor: 3): w2
    |> latchWidth|zig(prior: z1, width: w2): z2
    |> latchWidth|lean(prior: l1, width: w2): l2
    |> check(code: i, tick: 2, width: w2, z: z2, l: l2)
    |> sample(code: i, divisor: 9): w3
    |> latchWidth|zig(prior: z2, width: w3): z3
    |> latchWidth|lean(prior: l2, width: w3): l3
    |> check(code: i, tick: 3, width: w3, z: z3, l: l3)
    |> sample(code: i, divisor: 27): w4
    |> latchWidth|zig(prior: z3, width: w4): z4
    |> latchWidth|lean(prior: l3, width: w4): l4
    |> check(code: i, tick: 4, width: w4, z: z4, l: l4)

std/io:print.ln("81 sequences, 324 comparisons, zero divergences")
