// Test 8218: Lean CPU variant — the Lean leg of the AOT-foreign-variant seam.
//
// A `|lean` proc variant carries a Lean term as its body. The compiler wraps
// it in the contract's @[export] def and emits `koru_lean_<event-path>.lean`
// into the build root; Stage D's
// build_output.zig globs `*.lean`, runs `lean --c` (elan toolchain, pinned
// 4.25.0) to C, `clang -c` to an object, and links it via exe.addObjectFile
// plus libleanshared — the runtime leg MLIR's freestanding lowering doesn't
// need. The emitter declares `extern fn koru_lean_<event-path>` and a thin
// wrapper that calls it: the same shape 8209 pins for |mlir.
//
// Scalar calling convention on purpose (one i32 in, one i32 out): the
// smallest thing that proves Koru -> emitted Lean -> lean --c -> clang ->
// linked -> ran. Lean `Int32` exports as `uint32_t` — bit-identical ABI to
// the i32 the extern decl names.

import std/io

pub tor compute { value: i32 } -> i32

// Zig fallback — always works, and defines the answer the Lean variant must match.
proc compute|zig {
    return value * 2;
}

// Lean implementation — a term. The toolchain wraps it in
// `@[export koru_lean_compute] def koru_lean_compute (value : Int32) :
// Int32 := <body>`, generated from the tor, then `lean --c` compiles the
// file; the symbol and signature cannot drift because there is one source.
proc compute|lean {
    value * 2
}

// Explicitly select the Lean variant (the |variant suffix, resolved at compile
// time; the arg list is spaced — `|` greedily owns everything to whitespace).
compute|lean(value: 21): d |> std/io:print.ln("result: {{ d:d }}")
