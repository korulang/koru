// PINS the watch->effect emission path when the terminal arm DOES consume
// the called flow's result (docs/temporal.md row 5 companion to the
// watch-effect defect pin): `crossing_event.handler` binds
// `__koru_result`, `const c = __koru_result` consumes it, and the watch
// body compiles. ms 49 produces 98, ms 50 produces 100 — the handler
// runs per write, result flows to the print.

import std/io
import std/store

std/store:new(transport) { ms: 0[i64] }

pub tor crossing { current: i64 } -> i64
proc crossing|zig {
    return current * 2;
}

std/store:watch(transport)
! ms position |> crossing(current: position): c
    |> std/io:print.ln("crossed {{ c:d }}")

std/store:stored { transport.ms: 49 }
std/store:stored { transport.ms: 50 }
std/io:print.ln("after")
