// PINS: the cell-range + guard-refinement half — a store-cell cursor
// bounded by its own writes, refined by the guard fronting the access,
// proves a grid index the old pass floored.
//
//   st.dn is written only as the literal 8 -> cell [8,8].
//   st.pos is written 0 and st.pos + @intFromBool(st.pos < st.dn) —
//   the saturating cursor — so its cell stays bounded.
//   step's `if(st.pos < st.dn)` guard refines pos <= 7 inside then, so
//   rd's g[st.pos] read (grid size 16) proves and must emit __koru_wide,
//   never __koru_at.
//
// The value oracle: pos walks 0..7; rd() returns g[pos].v which is 5
// exactly once (pos==3) -> prints "pos=8 tmp=5".
import std/io
import std/grid
import std/store

std/grid:new(g, size: 16) { v: 0[i64] }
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

std/grid:stored { g[3].v: 5 }: _
|> std/store:stored { st.dn: 8, st.pos: 0, st.tmp: 0 }: _
|> step(): _
|> std/io:print.ln("pos={{ st.pos:d }} tmp={{ st.tmp:d }}")
