// PIN (2026-11-29, toolchain-gaps item 31): a VOID self-tail-call with no
// `: v -> v` forwarder must lower to the `__koru_self_loop: while (true)`
// reentry loop like any other tail self-call. Before the fix, isTailForwarder
// required >=1 child continuation, so a childless terminal self-invocation
// (`|> count(n: n - 1)` with conts: []) stayed a plain recursive
// `count_event.handler(...)` call — 20M hops overflow the native stack
// (~1.4M measured on the printing variant, /tmp/kztest/rec2.k) and the
// binary dies by segfault. The void guard is the soundness line: a
// childless call to a NON-void tor has a result path to preserve and
// must keep native emission.
//
// count decrements n to 0 on the else arm, prints "done" once on the then
// arm, and returns — post-fix the whole descent is one Zig-level loop.
import std/io

pub tor count { n: i64 }

count = if(n <= 0)
    | then
        |> std/io:print.ln("done")
    | else
        |> count(n: n - 1)

count(n: 20000000)
