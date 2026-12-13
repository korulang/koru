// Test 8226: AOT-linked variants (|llvm/|mlir/|lean) return ONE scalar
// through the extern channel — the foreign body cannot select among
// terminal branches. An event with two terminal branches invoked via
// |llvm must refuse at backend compile, not silently tag the result
// with the first branch (probe 2026-12-13: `classify|llvm(v:30)` printed
// `small=60` — .big was unreachable through the foreign leg).

import std/io

pub tor classify { v: i32 } | small i32 | big i32

proc classify|zig {
    return .{ .big = v * 10 };
}

proc classify|llvm {
    %r = mul i32 %v, 2
    ret i32 %r
}

classify|llvm(v: 30)
| small x |> std/io:print.ln("small={{x:d}}")
| big x |> std/io:print.ln("big={{x:d}}")
