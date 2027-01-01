// LINEAR + CLAMP pins: ease-linear lerps from->to by segment factor;
// times before the first key clamp to the first value and times past
// the last key clamp to the last value (cpp apply's idx==0 / idx==count
// arms). Pure function of t.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e1
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e1)
    |> std/track:key(tr, t: 4.0, value: 40.0, ease: e1)
    |> sample(tr, tm: -2.0): s2
    |> std/io:print.ln("t=-2 v={{ s2:f }}")
    |> sample(tr, tm: 0.0): s3
    |> std/io:print.ln("t=0 v={{ s3:f }}")
    |> sample(tr, tm: 1.0): s4
    |> std/io:print.ln("t=1 v={{ s4:f }}")
    |> sample(tr, tm: 1.5): s5
    |> std/io:print.ln("t=1.5 v={{ s5:f }}")
    |> sample(tr, tm: 2.0): s6
    |> std/io:print.ln("t=2 v={{ s6:f }}")
    |> sample(tr, tm: 4.0): s7
    |> std/io:print.ln("t=4 v={{ s7:f }}")
    |> sample(tr, tm: 9.0): s8
    |> std/io:print.ln("t=9 v={{ s8:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
