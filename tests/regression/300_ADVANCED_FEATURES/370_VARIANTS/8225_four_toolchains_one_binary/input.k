// Test 8225: four toolchains, one contract, one binary.
//
// The variant seam's strongest claim: `compute` is implemented FOUR times —
// inline Zig, MLIR text (mlir-opt -> mlir-translate -> clang), Lean 4
// (lean --c -> clang -> libleanshared + init ctor), and raw LLVM IR
// (clang -c -x ir) — and all four answers land in a single `a.out` from a
// single |> chain. Three synthesized variant-object links plus the inline
// zig leg; no variant is "foreign" to another.
//
// This is the composition claim behind the |llvm/|english work: the toolchain
// does not pick a winner, it links the contestants. If any leg's ABI, init
// ordering, or symbol naming regresses, the printed row diverges from
// expected.txt and the test goes red.

import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|mlir {
    %two = arith.constant 2 : i32
    %r = arith.muli %value, %two : i32
    return %r : i32
}

proc compute|lean {
    value * 2
}

proc compute|llvm {
    %r = mul i32 %value, 2
    ret i32 %r
}

compute(value: 21): z |> compute|mlir(value: 21): m |> compute|lean(value: 21): l |> compute|llvm(value: 21): w |> std/io:print.ln("zig={{z:d}} mlir={{m:d}} lean={{l:d}} llvm={{w:d}}")
