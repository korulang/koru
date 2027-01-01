// CLOCK pins (cpp LinearAnimationInstance::advance, oneShot arm): the
// caller owns time — speed scales it, direction reverses it, one_shot
// clamps local time to the domain. speed 2 reaches the end key at
// caller t=5 (local 10); past it the value clamps. Re-clocking the same
// track to reverse plays hi->lo: caller t=0 reads local 10.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e15
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e15)
    |> std/track:key(tr, t: 10.0, value: 100.0, ease: e15)
    |> std/track:one-shot(): lm5
    |> std/track:forward(): dr6
    |> std/track:clock(tr, loop: lm5, speed: 2.0, direction: dr6)
    |> sample(tr, tm: 1.0): s7
    |> std/io:print.ln("fwd t=1 v={{ s7:f }}")
    |> sample(tr, tm: 4.0): s8
    |> std/io:print.ln("fwd t=4 v={{ s8:f }}")
    |> sample(tr, tm: 6.0): s9
    |> std/io:print.ln("fwd t=6 v={{ s9:f }}")
    |> sample(tr, tm: 100.0): s10
    |> std/io:print.ln("fwd t=100 v={{ s10:f }}")
    |> std/track:reverse(): dr11
    |> std/track:clock(tr, loop: lm5, speed: 1.0, direction: dr11)
    |> sample(tr, tm: 0.0): s12
    |> std/io:print.ln("rev t=0 v={{ s12:f }}")
    |> sample(tr, tm: 2.0): s13
    |> std/io:print.ln("rev t=2 v={{ s13:f }}")
    |> sample(tr, tm: 20.0): s14
    |> std/io:print.ln("rev t=20 v={{ s14:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
