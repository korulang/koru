// HOLD + EXACT-ENDPOINT pins (cpp KeyedProperty::apply): a hold ease
// holds the FROM key's value for the whole open segment; landing exactly
// on a key takes THAT key's value — the to-frame wins, never a blend;
// before the first key and past the last the value clamps to the end
// keys. at(t) is a pure function of t — no clock, no hidden state.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-hold(): e1
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e1)
    |> std/track:ease-linear(): e2
    |> std/track:key(tr, t: 1.0, value: 10.0, ease: e2)
    |> std/track:key(tr, t: 2.0, value: 20.0, ease: e2)
    |> sample(tr, tm: 0.0): s3
    |> std/io:print.ln("t=0 v={{ s3:f }}")
    |> sample(tr, tm: 0.5): s4
    |> std/io:print.ln("t=0.5 v={{ s4:f }}")
    |> sample(tr, tm: 0.999): s5
    |> std/io:print.ln("t=0.999 v={{ s5:f }}")
    |> sample(tr, tm: 1.0): s6
    |> std/io:print.ln("t=1 v={{ s6:f }}")
    |> sample(tr, tm: 1.5): s7
    |> std/io:print.ln("t=1.5 v={{ s7:f }}")
    |> sample(tr, tm: 2.0): s8
    |> std/io:print.ln("t=2 v={{ s8:f }}")
    |> sample(tr, tm: 3.0): s9
    |> std/io:print.ln("t=3 v={{ s9:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
