// SCRIPTED-EASE pin: ease-scripted cannot evaluate inside the track —
// at() surfaces the | scripted arm carrying {from, to, factor} and the
// consumer applies its own transform (Koru has no runtime closures; the
// scripted interpolator is the consumer's hook). Also pins that the
// scripted ease governs ONLY its own segment — the next segment's
// linear ease evaluates normally — and that exact key instants still
// take key values without firing the hook.
// The consumer's scripted transform: quadratic ease applied to the
// surfaced factor.
tor quad { a: f64, b: f64, u: f64 } -> f64
quad -> a + (b - a) * u * u

tor show { tr: *std/track:Track<track>, tm: f64 }
show = std/track:at(tr, t: tm)
    | value v |> std/io:print.ln("t={{ tm:f }} v={{ v:f }}")
    | empty |> std/io:print.ln("t={{ tm:f }} empty")
    | scripted s
        |> quad(a: s.from, b: s.to, u: s.factor): qv
        |> std/io:print.ln("t={{ tm:f }} scripted from={{ s.from:f }} to={{ s.to:f }} factor={{ s.factor:f }} quad={{ qv:f }}")

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-scripted(): e1
    |> std/track:key(tr, t: 0.0, value: 10.0, ease: e1)
    |> std/track:ease-linear(): e2
    |> std/track:key(tr, t: 1.0, value: 20.0, ease: e2)
    |> std/track:key(tr, t: 2.0, value: 40.0, ease: e2)
    |> show(tr, tm: 0.0)
    |> show(tr, tm: 0.5)
    |> show(tr, tm: 1.0)
    |> show(tr, tm: 1.5)
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
