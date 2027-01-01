// PING-PONG pins (cpp advance ping-pong arm): local time folds a
// triangle wave over 2*range — t=12 folds to local 8 (80, not 120),
// t=22 folds to local 2. The fold is symmetric: t and 2*range - t read
// the same value.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e9
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e9)
    |> std/track:key(tr, t: 10.0, value: 100.0, ease: e9)
    |> std/track:ping-pong(): lm1
    |> std/track:forward(): dr2
    |> std/track:clock(tr, loop: lm1, speed: 1.0, direction: dr2)
    |> sample(tr, tm: 5.0): s3
    |> std/io:print.ln("t=5 v={{ s3:f }}")
    |> sample(tr, tm: 12.0): s4
    |> std/io:print.ln("t=12 v={{ s4:f }}")
    |> sample(tr, tm: 15.0): s5
    |> std/io:print.ln("t=15 v={{ s5:f }}")
    |> sample(tr, tm: 22.0): s6
    |> std/io:print.ln("t=22 v={{ s6:f }}")
    |> sample(tr, tm: 25.0): s7
    |> std/io:print.ln("t=25 v={{ s7:f }}")
    |> sample(tr, tm: 35.0): s8
    |> std/io:print.ln("t=35 v={{ s8:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
