// CROSSING-WINDOW pins, loop forward (cpp KFC loop re-fire): a span that
// wraps the domain end fires TWO windows — the overshoot tail
// (lp, hi + (lc - lo)] and the literal-0 restart (0, lc] whose lo_inc is
// (lo == 0), matching the cpp double report of the same keyed callback.
// Non-wrapping spans fire one window as usual.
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
    |> std/track:loop(): lm1
    |> std/track:forward(): dr2
    |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr2)
    |> showwin(tr, tag: "a", prev: 2.0, curr: 8.0)
    |> showwin(tr, tag: "b", prev: 8.0, curr: 12.0)
    |> showwin(tr, tag: "c", prev: 12.0, curr: 14.0)
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
