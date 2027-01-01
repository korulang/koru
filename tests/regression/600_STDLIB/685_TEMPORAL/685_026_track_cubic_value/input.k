// CUBIC-VALUE pins (cpp CubicValueInterpolator): unlike cubic-bezier —
// which eases the factor then lerps — cubic-value solves the same x
// spline but evaluates a power basis whose control ordinates y1/y2 are
// in the track's VALUE units, producing the value directly. Pins the
// distinct math: control ordinates 10 and 90 inside a 0->100 segment.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-cubic-value(x1: 0.3, y1: 10.0, x2: 0.7, y2: 90.0): e1
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e1)
    |> std/track:ease-linear(): e2
    |> std/track:key(tr, t: 1.0, value: 100.0, ease: e2)
    |> sample(tr, tm: 0.25): s3
    |> std/io:print.ln("t=0.25 v={{ s3:f }}")
    |> sample(tr, tm: 0.5): s4
    |> std/io:print.ln("t=0.5 v={{ s4:f }}")
    |> sample(tr, tm: 0.75): s5
    |> std/io:print.ln("t=0.75 v={{ s5:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
