// LOOP pins (cpp advance loop arm): local time wraps with posMod over
// the domain — caller t=10 lands back on local 0 (value 0, not 100),
// negative caller times wrap forward (t=-3 -> local 7). Re-clocking to
// reverse wraps the other way (t=3 -> local 7, t=8 -> local 2).
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e12
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e12)
    |> std/track:key(tr, t: 10.0, value: 100.0, ease: e12)
    |> std/track:loop(): lm1
    |> std/track:forward(): dr2
    |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr2)
    |> sample(tr, tm: 5.0): s3
    |> std/io:print.ln("fwd t=5 v={{ s3:f }}")
    |> sample(tr, tm: 10.0): s4
    |> std/io:print.ln("fwd t=10 v={{ s4:f }}")
    |> sample(tr, tm: 15.0): s5
    |> std/io:print.ln("fwd t=15 v={{ s5:f }}")
    |> sample(tr, tm: 25.0): s6
    |> std/io:print.ln("fwd t=25 v={{ s6:f }}")
    |> sample(tr, tm: -3.0): s7
    |> std/io:print.ln("fwd t=-3 v={{ s7:f }}")
    |> sample(tr, tm: 9.999): s8
    |> std/io:print.ln("fwd t=9.999 v={{ s8:f }}")
    |> std/track:reverse(): dr9
    |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr9)
    |> sample(tr, tm: 3.0): s10
    |> std/io:print.ln("rev t=3 v={{ s10:f }}")
    |> sample(tr, tm: 8.0): s11
    |> std/io:print.ln("rev t=8 v={{ s11:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
