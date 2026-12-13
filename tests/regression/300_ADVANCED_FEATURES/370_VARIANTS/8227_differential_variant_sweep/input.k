// Test 8227: differential variant sweep — the first self-comparing
// differential test in the suite.
//
// 8220/8225 print both columns and let the golden diff them; the comparison
// there is TEXTUAL and the inputs are hand-enumerated. This test moves both
// pieces inside the program: `~for(0..N) ! each i` sweeps the input space,
// the flow calls every variant leg per lap, and `check` — a zig oracle tor —
// compares the foreign legs against the zig leg live and exits nonzero on
// the first divergence, naming the leg and the input. The golden is one
// line: the sweep completed. A red here is always a real semantic
// divergence, never a stale golden.
//
// The input space is the agreement region on purpose: positive i32 well
// under overflow. Negative literals and overflow semantics (zig checked vs
// lean Int32 wrapping vs llvm `mul` UB-on-poison) are exactly what a
// differential harness exists to discover — that is the NEXT rung, not
// assumed agreement here.

import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|lean {
    value * 2
}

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
! each i |> narrow(v: i): n |> compute|zig(value: n): z |> compute|lean(value: n): l |> check(in: n, expected: z, actual: l, leg: "lean") |> compute|llvm(value: n): w |> check(in: n, expected: z, actual: w, leg: "llvm") |> compute|mlir(value: n): m |> check(in: n, expected: z, actual: m, leg: "mlir")

std/io:print.ln("sweep done: 500 inputs x 3 foreign legs, zero divergences")
