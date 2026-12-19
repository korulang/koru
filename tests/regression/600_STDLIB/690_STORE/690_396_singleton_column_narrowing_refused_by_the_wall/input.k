// Zig rejects the generated assignment. C permits that conversion, so
// Koru must reject the proven narrowing before it emits C.

import std/io
import std/store

std/store:new(gauge) { x: 0.0[f32] }
std/store:new(src) { big: 0.25[f64] }

std/store:stored { gauge.x: src.big }

std/io:print.ln("done")
