// Composite one straight color channel onto an opaque background.
// Generate the full byte cube through a single Koru consumer.

pub tor composite { color: i32, alpha: i32, background: i32 } -> i32
proc composite|zig {
    const biased = color * alpha + (255 - alpha) * background + 128;
    return (biased + (biased >> 8)) >> 8;
}
proc composite|lean {
    (color * alpha + (255 - alpha) * background + 127) / 255
}

tor component { index: usize, shift: usize } -> i32
proc component|zig {
    return @intCast((index >> @intCast(shift)) & 255);
}

tor check { index: usize, color: i32, alpha: i32, background: i32, z: i32, l: i32 }
proc check|zig {
    const std = @import("std");
    const Sweep = struct { var seen: usize = 0; };
    if (index != Sweep.seen or color + 256 * alpha + 65536 * background != index)
        @panic("out-of-order channel triple");
    if (z != l) {
        std.debug.print("color={d} alpha={d} background={d} zig={d} lean={d}\n", .{color, alpha, background, z, l});
        std.process.exit(1);
    }
    Sweep.seen += 1;
    if (Sweep.seen == 16777216) std.debug.print("{d} channel triples matched\n", .{Sweep.seen});
}

for(0..16777216)
! each i |> component(index: i, shift: 0): c
    |> component(index: i, shift: 8): a
    |> component(index: i, shift: 16): b
    |> composite|zig(color: c, alpha: a, background: b): z
    |> composite|lean(color: c, alpha: a, background: b): l
    |> check(index: i, color: c, alpha: a, background: b, z, l)
