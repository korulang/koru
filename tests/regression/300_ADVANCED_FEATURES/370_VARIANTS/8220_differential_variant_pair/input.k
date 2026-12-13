// Test 8220: differential variant pair — two implementations of ONE contract
// invoked in the SAME binary and compared.
//
//   ~proc compute|zig  — native Zig body (the reference impl)
//   ~proc compute|lean — Lean body via lean --c -> clang -> .o -> libleanshared
//
// handler__zig and the koru_lean_compute extern coexist; each call site
// selects its variant explicitly. This is the smallest honest form of
// differential testing: one contract, two implementations, one run, and the
// expected.txt golden is the comparator.
//
// If a future change breaks either leg — a bad ABI coercion, a dropped
// init-constructor, a variant dispatch regression — the two columns diverge
// and this test goes red.

import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|lean {
    value * 2
}

compute(value: 0): z0 |> compute|lean(value: 0): l0 |> std/io:print.ln("in=0    zig={{z0:d}} lean={{l0:d}}")
compute(value: 21): z1 |> compute|lean(value: 21): l1 |> std/io:print.ln("in=21   zig={{z1:d}} lean={{l1:d}}")
compute(value: 1000): z2 |> compute|lean(value: 1000): l2 |> std/io:print.ln("in=1000 zig={{z2:d}} lean={{l2:d}}")
compute(value: -7): z3 |> compute|lean(value: -7): l3 |> std/io:print.ln("in=-7   zig={{z3:d}} lean={{l3:d}}")
