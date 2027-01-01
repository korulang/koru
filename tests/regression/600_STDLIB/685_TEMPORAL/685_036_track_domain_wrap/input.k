// DOMAIN pins: domain(tr, lo, hi) sets the work-area extent the clock
// wraps over — it can differ from the key span. Here domain [0,20]
// wraps caller t into local [0,20) while keys live at t=5 and t=15:
// local times outside the key span clamp to the end keys (local 19 ->
// 150, local 2 -> 50), and a mid-span local reads the lerp (local 10 ->
// 100). The wrap window hi overshoots the domain exactly as cpp's
// hiT + (lc - loT) does — windows are not clamped to [lo,hi].
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

tor showwin { tr: *std/track:Track<track>, tag: string, prev: f64, curr: f64 }
showwin = std/track:crossings(tr, prev, curr)
    ! window w |> std/io:print.ln("{{ tag:s }} win lo={{ w.lo:f }} li={{ w.lo_inc:any }} hi={{ w.hi:f }} hi={{ w.hi_inc:any }}")
    | done n |> std/io:print.ln("{{ tag:s }} done={{ n:d }}")

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e6
    |> std/track:key(tr, t: 5.0, value: 50.0, ease: e6)
    |> std/track:key(tr, t: 15.0, value: 150.0, ease: e6)
    |> std/track:domain(tr, lo: 0.0, hi: 20.0)
        | set
            |> std/track:loop(): lm1
            |> std/track:forward(): dr2
            |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr2)
            |> showwin(tr, tag: "a", prev: 19.0, curr: 22.0)
            |> showwin(tr, tag: "b", prev: 0.0, curr: 0.0)
            |> sample(tr, tm: 19.0): s3
            |> std/io:print.ln("t=19 v={{ s3:f }}")
            |> sample(tr, tm: 22.0): s4
            |> std/io:print.ln("t=22 v={{ s4:f }}")
            |> sample(tr, tm: 30.0): s5
            |> std/io:print.ln("t=30 v={{ s5:f }}")
            |> std/track:free(tr)
        | err e2 |> std/io:print.ln("domain err {{ e2:s }}")
| err e |> std/io:print.ln("ERR {{ e:s }}")
