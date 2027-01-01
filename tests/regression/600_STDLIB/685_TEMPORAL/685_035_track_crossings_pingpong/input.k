// CROSSING-WINDOW pins, ping-pong (documented approximation): cpp
// ping-pong advance produces per-leg forward/reverse reports; the
// crossings surface collapses each span to ONE closed window covering
// [min(lp,lc), max(lp,lc)] — a deliberate over-approximation of the
// bounce, pinned here so the collapse is explicit, not accidental.
tor showwin { tr: *std/track:Track<track>, tag: string, prev: f64, curr: f64 }
showwin = std/track:crossings(tr, prev, curr)
    ! window w |> std/io:print.ln("{{ tag:s }} win lo={{ w.lo:f }} li={{ w.lo_inc:any }} hi={{ w.hi:f }} hi={{ w.hi_inc:any }}")
    | done n |> std/io:print.ln("{{ tag:s }} done={{ n:d }}")

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e3
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e3)
    |> std/track:key(tr, t: 10.0, value: 100.0, ease: e3)
    |> std/track:ping-pong(): lm1
    |> std/track:forward(): dr2
    |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr2)
    |> showwin(tr, tag: "a", prev: 3.0, curr: 7.0)
    |> showwin(tr, tag: "b", prev: 7.0, curr: 12.0)
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
