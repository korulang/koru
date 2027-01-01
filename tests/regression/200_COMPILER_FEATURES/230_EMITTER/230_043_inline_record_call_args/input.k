import std/io

pub tor advance { x: f64, s: f64, y: f64 } -> { x: f64, s: f64, y: f64 }
advance -> { x, s, y: @mulAdd(f64, x, s, y) }

advance(x: 2.0, s: 3.0, y: 4.0): r
|> std/io:print.ln("{{ r.x:d }} {{ r.s:d }} {{ r.y:d }}")
