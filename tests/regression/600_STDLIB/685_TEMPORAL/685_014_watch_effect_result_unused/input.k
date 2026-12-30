// Store-to-effect watch: a field watch calls an effect-only producer.
// Ported verbatim from ../koru-rive/probes/temporal/tests/watch-effect
// per docs/temporal.md "Related work" — expected output once the
// __koru_result defect is fixed: "marker 50" then "after".
// Pinned BROKEN: backend refuses the unused `const __koru_result`
// binding in the generated watch body (see BUG.md).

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
