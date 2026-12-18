// Test 8221: an explicit `|zig` call site resolves to the DEFAULT handler.
//
// `|zig` is the default variant — procs tagged with it are consumed as the
// main impl and emit as bare `handler` (main.zig's default_lang /
// comptime_default_lang ruling; findDefaultZigProc/procIsZig on the decl
// side). `handler__zig` is never emitted, so `f|zig(...)` must write
// `handler` — the explicit spelling and the bare spelling are the same call.

import std/io

pub tor ping { x: i32 } -> i32

proc ping|zig {
    return x + 1;
}

ping|zig(x: 41): d |> std/io:print.ln("explicit {{ d:d }}")
ping(x: 1): e |> std/io:print.ln("bare {{ e:d }}")
