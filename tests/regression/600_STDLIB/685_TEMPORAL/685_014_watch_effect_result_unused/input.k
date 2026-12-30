// Store-to-effect watch: a field watch calls an effect-only producer.
// Based on ../koru-rive/probes/temporal/tests/watch-effect
// No terminal arm consumes the handler result. The effect must still run.

import std/io
import std/store

pub tor crossing { current: i64 }
! marker i64
proc crossing|zig {
    if (current >= 50) marker(current);
}

std/store:new(transport) { ms: 0[i64] }
std/store:watch(transport)
! ms position |> crossing(current: position)
    ! marker value |> std/io:print.ln("marker {{ value:d }}")

std/store:stored { transport.ms: 49 }
std/store:stored { transport.ms: 50 }
std/io:print.ln("after")
