// Test 8209: MLIR CPU variant — the root of the MLIR AOT backend.
//
// A `|mlir` proc variant carries MLIR ops as its body — the toolchain wraps
// them in `func.func @koru_mlir_<event-path>(<contract params>) -> <ret>`,
// generated from the tor, then routes the file through the MLIR toolchain
// ahead of time — mlir-opt -> mlir-translate -> clang -c, pinned to LLVM/MLIR
// 19 — and links the object into the output binary. The emitter declares the
// extern symbol (`koru_mlir_<event-path>`) and a thin wrapper that calls it;
// no runtime machinery. Mirrors 8205's zig+gpu variant coexistence, for a
// target that actually runs.
//
// Scalar calling convention on purpose (one i32 in, one i32 out): the smallest
// thing that proves Koru -> emitted MLIR -> lowered -> linked -> ran. The loop
// shape is 8210; compiler-GENERATED kernels and the buffer ABI are
// 390_100/101/102.

import std/io

pub tor compute { value: i32 } -> i32

// Zig fallback — always works, and defines the answer the MLIR variant must match.
proc compute|zig {
    return value * 2;
}

// MLIR implementation — ops inside one func.func; the toolchain wraps the
// body in the contract's signature (`func.func @koru_mlir_compute(%value:
// i32) -> i32`), so the body never restates the symbol or the ABI.
proc compute|mlir {
    %two = arith.constant 2 : i32
    %r = arith.muli %value, %two : i32
    return %r : i32
}

// Explicitly select the MLIR variant (the |variant suffix, resolved at compile time).
compute|mlir(value: 21): d |> std/io:print.ln("result: {{ d:d }}")
