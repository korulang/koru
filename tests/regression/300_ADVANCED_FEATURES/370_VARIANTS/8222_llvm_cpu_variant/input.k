// Test 8222: LLVM IR CPU variant — the |llvm leg of the AOT-foreign-variant
// seam, and the thinnest one: no front-end pipeline at all.
//
// A `|llvm` proc variant carries an opaque LLVM IR text body. The compiler
// emits it as `koru_llvm_<event-path>.ll` into the build root; Stage D's
// build_output.zig globs `*.ll` and runs `clang -c -x ir` straight to an
// object — the same clang step the |mlir pipe ends on, minus mlir-opt and
// mlir-translate. No runtime library leg (LLVM IR is freestanding — lean
// needed libleanshared + an init constructor; llvm needs neither). The
// emitter declares `extern fn koru_llvm_<event-path>` and a thin wrapper
// that calls it: the same shape 8209 pins for |mlir and 8218 for |lean.
//
// Scalar calling convention on purpose (one i32 in, one i32 out): the
// smallest thing that proves Koru -> emitted LLVM IR -> clang -c ->
// linked -> ran. This is also the rung under "output ASM or whatever" —
// `llc`/`opt`/`clang -S` all consume the same .ll.

import std/io

pub tor compute { value: i32 } -> i32

// Zig fallback — always works, and defines the answer the LLVM variant must match.
proc compute|zig {
    return value * 2;
}

// LLVM IR implementation — instruction text only. The toolchain wraps the
// body in `define i32 @koru_llvm_compute(i32 %value)` generated from the
// contract: the symbol name and signature come from the tor declaration,
// and the body's `%value` is the contract's field name. No target triple:
// clang assumes the host, which is all a PoC variant needs.
proc compute|llvm {
    %r = mul i32 %value, 2
    ret i32 %r
}

// Explicitly select the LLVM variant (the |variant suffix, resolved at compile
// time; the arg list is spaced — `|` greedily owns everything to whitespace).
compute|llvm(value: 21): d |> std/io:print.ln("result: {{ d:d }}")
