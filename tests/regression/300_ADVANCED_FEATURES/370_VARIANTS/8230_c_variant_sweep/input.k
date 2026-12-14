// Same inputs as 8227, plus a native C implementation of the same tor.
import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|lean {
    value * 2
}

proc compute|c { return value * 2; }

proc compute|llvm {
    %r = mul i32 %value, 2
    ret i32 %r
}

proc compute|mlir {
    %two = arith.constant 2 : i32
    %r = arith.muli %value, %two : i32
    return %r : i32
}

tor narrow { v: usize } -> i32

proc narrow|zig {
    return @intCast(v);
}

tor check { in: i32, expected: i32, actual: i32, leg: string }

proc check|zig {
    const std = @import("std");
    if (expected != actual) {
        std.debug.print("DIVERGENCE leg={s} in={d} zig={d} other={d}\n", .{ leg, in, expected, actual });
        std.process.exit(1);
    }
}

for(0..500)
! each i |> narrow(v: i): n |> compute|zig(value: n): z |> compute|c(value: n): c |> check(in: n, expected: z, actual: c, leg: "c") |> compute|lean(value: n): l |> check(in: n, expected: z, actual: l, leg: "lean") |> compute|llvm(value: n): w |> check(in: n, expected: z, actual: w, leg: "llvm") |> compute|mlir(value: n): m |> check(in: n, expected: z, actual: m, leg: "mlir")

std/io:print.ln("sweep done: 500 inputs x 4 foreign legs, zero divergences")
