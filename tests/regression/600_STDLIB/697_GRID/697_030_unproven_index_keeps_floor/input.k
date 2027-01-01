// PINS: the negative direction — an index the range pass cannot prove
// KEEPS its `__koru_at` floor. `rd`'s `x` param is fed `g[3].v - 40`: a
// grid read is opaque to the analysis, so `x` joins `top` and the `g[x]`
// read inside rd's arrow body must stay checked even though the runtime
// value (42 - 40 = 2) is comfortably in range.
//
// The literal `g[3]`/`g[2]` accesses ARE proven and must drop the floor —
// the pin checks both spellings in one file.
//
// The value oracle: x = 42 - 40 = 2, g[2].v = 9 -> prints 9.
import std/io
import std/grid

std/grid:new(g, size: 8) { v: 0[i64] }
std/grid:stored { g[2].v: 9 }
std/grid:stored { g[3].v: 42 }

pub tor rd { x: i64 } -> i64
rd -> g[@as(usize, @intCast(x))].v

// A successful write at min(7, y) bounds the clamped index only.
// Even y = 8 could pass that write. Keep the later read at y checked.
pub tor original { y: i64 } -> i64
original -> g[y].v

pub tor clamped { y: i64 } -> i64
clamped = std/grid:stored { g[@min(7, y)].v: 9 }
    |> original(y): value -> value

clamped(y: g[3].v - 40): _
|> rd(x: g[3].v - 40): r
|> std/io:print.ln("{{ r:d }}")
