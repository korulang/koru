// CROSSING-WINDOW pins, one_shot forward (cpp KFC windows): (prev,curr]
// maps to a local span and fires one closed-ish window — lo_inc only
// when lo sits at the domain start, hi_inc always true forward. A span
// that clamps at the domain end still fires once; a zero-length span
// fires nothing. done reports the window count.
tor showwin { tr: *std/track:Track<track>, tag: string, prev: f64, curr: f64 }
showwin = std/track:crossings(tr, prev, curr)
    ! window w |> std/io:print.ln("{{ tag:s }} win lo={{ w.lo:f }} li={{ w.lo_inc:any }} hi={{ w.hi:f }} hi={{ w.hi_inc:any }}")
    | done n |> std/io:print.ln("{{ tag:s }} done={{ n:d }}")

import std/io
import std/track

std/track:new()
| track tr
    |> std/track:ease-linear(): e1
    |> std/track:key(tr, t: 0.0, value: 0.0, ease: e1)
    |> std/track:key(tr, t: 10.0, value: 100.0, ease: e1)
    |> showwin(tr, tag: "a", prev: 0.0, curr: 3.0)
    |> showwin(tr, tag: "b", prev: 3.0, curr: 5.0)
    |> showwin(tr, tag: "c", prev: 5.0, curr: 12.0)
    |> showwin(tr, tag: "d", prev: 10.0, curr: 10.0)
    |> std/track:free(tr)
| err e |> std/io:print.ln("ERR {{ e:s }}")
