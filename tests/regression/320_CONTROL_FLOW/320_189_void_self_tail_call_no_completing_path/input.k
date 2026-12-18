// PIN (2026-11-29, toolchain-gaps item 33): a VOID self-tail-call whose
// every path re-enters must NOT get the loop-bottom `return;`. Gap 31's
// widening emits `return;` inside `__koru_self_loop: while (true)` so
// completing paths can exit — but when no path completes, that `return;`
// is unreachable and Zig rejects the emit ("unreachable code / control
// flow is diverted here"). Pre-fix this shape died at the backend compile;
// post-fix the self-loop omits the `return;` — `while (true) { ...;
// continue :__koru_self_loop; }` is a legal infinite loop.
//
// This is the beji-dispatcher Phase 2 shape: infinite iteration with
// effect steps before the tail call. Compile-only — the program never
// terminates by design.
import std/io

pub tor count { n: i64 }

count =
    std/io:print.ln("tick {{ n:d }}")
    |> count(n: n - 1)

count(n: 0)
