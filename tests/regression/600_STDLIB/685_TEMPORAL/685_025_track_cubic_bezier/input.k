// CUBIC-BEZIER pins (cpp CubicEaseInterpolator + CubicInterpolatorSolver):
// the factor solves x(t)=f over an 11-sample spline table with 4 Newton
// iterations (bisection below slope 0.001), then y(t) evaluates the same
// basis and lerps from->to. Two asymmetric curves on adjacent segments —
// the second is the symmetric ease-in-out whose midpoint must read the
// exact value midpoint.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-cubic-bezier(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1.0): e1
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e1)
    |> std/track:ease-cubic-bezier(x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0): e2
    |> std/track:key(tr, t: 1.0, value: 100.0, ease: e2)
    |> std/track:ease-linear(): e3
    |> std/track:key(tr, t: 2.0, value: 200.0, ease: e3)
    |> sample(tr, tm: 0.25): s4
    |> std/io:print.ln("t=0.25 v={{ s4:f }}")
    |> sample(tr, tm: 0.5): s5
    |> std/io:print.ln("t=0.5 v={{ s5:f }}")
    |> sample(tr, tm: 0.75): s6
    |> std/io:print.ln("t=0.75 v={{ s6:f }}")
    |> sample(tr, tm: 1.25): s7
    |> std/io:print.ln("t=1.25 v={{ s7:f }}")
    |> sample(tr, tm: 1.5): s8
    |> std/io:print.ln("t=1.5 v={{ s8:f }}")
    |> sample(tr, tm: 1.75): s9
    |> std/io:print.ln("t=1.75 v={{ s9:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
