// PINS: the negative direction — the SAME cursor shape, but st.dn is
// fed by a grid read, which is opaque to the analysis. The cell joins
// `top`, the `st.pos < st.dn` guard refines nothing, and the
// cell-derived index must KEEP its `__koru_at` floor even though the
// runtime values (dn=8, pos 0..7) are comfortably in range.
//
// The literal `src[0]` write and `g[3]` write DO prove and must drop
// the floor — the pin checks both spellings in one file.
//
// The value oracle is identical to the positive pin: dn=8 at runtime,
// pos walks 0..7 -> prints "pos=8 tmp=5".
import std/io
import std/grid
import std/store

std/grid:new(g, size: 16) { v: 0[i64] }
std/grid:new(src, size: 4) { v: 0[i64] }
std/grid:stored { src[0].v: 8, g[3].v: 5 }
std/store:new(st) { pos: 0[i64], dn: 0[i64], tmp: 0[i64] }

pub tor ret0 {} -> i64
ret0 -> 0

pub tor rd {} -> i64
rd = if(st.pos < st.dn)
| then -> g[@as(usize, @intCast(st.pos))].v
| else -> 0

pub tor step {} -> i64
step = if(st.pos < st.dn)
| then
    |> rd(): v
    |> std/store:stored { st.tmp: st.tmp + v, st.pos: st.pos + @intFromBool(st.pos < st.dn) }
    |> step(): q -> q
| else -> 0

std/store:stored { st.dn: src[@as(usize, @intCast(0))].v, st.pos: 0, st.tmp: 0 }: _
|> step(): _
|> std/io:print.ln("pos={{ st.pos:d }} tmp={{ st.tmp:d }}")
