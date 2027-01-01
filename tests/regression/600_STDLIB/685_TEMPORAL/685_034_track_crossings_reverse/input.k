// CROSSING-WINDOW pins, reverse (cpp KFC reverse windows): direction
// flips the window shape to [lo,hi) — lo_inc always true, hi_inc only
// when hi sits at the domain end. A wrapping reverse span under loop
// fires the (lo, lp] / (lc, hi] pair. Re-clocking to one_shot reverse
// restores the clamped single window.
tor showwin { tr: *std/track:Track<track>, tag: string, prev: f64, curr: f64 }
showwin = std/track:crossings(tr, prev, curr)
    ! window w |> std/io:print.ln("{{ tag:s }} win lo={{ w.lo:f }} li={{ w.lo_inc:any }} hi={{ w.hi:f }} hi={{ w.hi_inc:any }}")
    | done n |> std/io:print.ln("{{ tag:s }} done={{ n:d }}")

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e4
    |> std/track:key(tr, t: 5.0, value: 50.0, ease: e4)
    |> std/track:key(tr, t: 15.0, value: 150.0, ease: e4)
    |> std/track:loop(): lm1
    |> std/track:reverse(): dr2
    |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr2)
    |> showwin(tr, tag: "a", prev: 1.0, curr: 3.0)
    |> showwin(tr, tag: "b", prev: 3.0, curr: 9.0)
    |> showwin(tr, tag: "c", prev: 9.0, curr: 11.0)
    |> std/track:one-shot(): lm3
    |> std/track:clock(tr, loop: lm3, speed: 1.0, direction: dr2)
    |> showwin(tr, tag: "d", prev: 0.0, curr: 2.0)
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
