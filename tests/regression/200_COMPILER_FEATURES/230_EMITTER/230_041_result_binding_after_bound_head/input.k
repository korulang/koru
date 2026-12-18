// Pins a user `: result` binding on a chain step after an earlier timing-style
// `: start` binding. `result` is user surface; compiler-owned chain temporaries
// must not occupy that name in emitted Zig.

import std/time
import std/io

tor produce {} -> i128
produce -> 1

tor consume-start { start: i128 }
proc consume-start|zig {
    _ = start;
}

tor run {}

run = std/time:now(): start |> produce(): result |> consume-start(start) |> std/io:print.ln("{{ result:d }}")

run()
