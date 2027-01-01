// ELASTIC pins (cpp ElasticEase/ElasticInterpolator): decaying-sine
// transform eased in value space — values overshoot and undershoot the
// endpoints, never clamped. Covers all three easing kinds plus the
// amplitude<1 computeActualAmplitude lerp path. period 0.3, amplitude
// 1.0 on the first three segments and 0.5 on the fourth.
tor sample { tr: *std/track:Track<track>, tm: f64 } -> f64
sample = std/track:at(tr, t: tm)
    | value v -> v
    | empty -> -999999.0
    | scripted s -> s.from + (s.to - s.from) * s.factor

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:easing-in(): ek1
    |> std/track:ease-elastic(amplitude: 1.0, period: 0.3, easing: ek1): e2
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e2)
    |> std/track:easing-out(): ek3
    |> std/track:ease-elastic(amplitude: 1.0, period: 0.3, easing: ek3): e4
    |> std/track:key(tr, t: 1.0, value: 100.0, ease: e4)
    |> std/track:easing-in-out(): ek5
    |> std/track:ease-elastic(amplitude: 1.0, period: 0.3, easing: ek5): e6
    |> std/track:key(tr, t: 2.0, value: 200.0, ease: e6)
    |> std/track:easing-out(): ek7
    |> std/track:ease-elastic(amplitude: 0.5, period: 0.3, easing: ek7): e8
    |> std/track:key(tr, t: 3.0, value: 300.0, ease: e8)
    |> std/track:ease-linear(): e9
    |> std/track:key(tr, t: 4.0, value: 400.0, ease: e9)
    |> sample(tr, tm: 0.25): s10
    |> std/io:print.ln("t=0.25 v={{ s10:f }}")
    |> sample(tr, tm: 0.5): s11
    |> std/io:print.ln("t=0.5 v={{ s11:f }}")
    |> sample(tr, tm: 0.75): s12
    |> std/io:print.ln("t=0.75 v={{ s12:f }}")
    |> sample(tr, tm: 1.25): s13
    |> std/io:print.ln("t=1.25 v={{ s13:f }}")
    |> sample(tr, tm: 1.5): s14
    |> std/io:print.ln("t=1.5 v={{ s14:f }}")
    |> sample(tr, tm: 1.75): s15
    |> std/io:print.ln("t=1.75 v={{ s15:f }}")
    |> sample(tr, tm: 2.25): s16
    |> std/io:print.ln("t=2.25 v={{ s16:f }}")
    |> sample(tr, tm: 2.5): s17
    |> std/io:print.ln("t=2.5 v={{ s17:f }}")
    |> sample(tr, tm: 2.75): s18
    |> std/io:print.ln("t=2.75 v={{ s18:f }}")
    |> sample(tr, tm: 3.25): s19
    |> std/io:print.ln("t=3.25 v={{ s19:f }}")
    |> sample(tr, tm: 3.5): s20
    |> std/io:print.ln("t=3.5 v={{ s20:f }}")
    |> sample(tr, tm: 3.75): s21
    |> std/io:print.ln("t=3.75 v={{ s21:f }}")
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
