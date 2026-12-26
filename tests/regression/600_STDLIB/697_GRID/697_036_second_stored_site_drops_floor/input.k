// PINS: the decl memo inside grid.range must not outlive the items array
// it points into. Every `stored` site appends two items and the transform
// runner rebuilds program.items, so a LATER site's analyze resolves decls
// against a fresh array — a compile-wide memo of *EventDecl hands it
// pointers into the dead one, every ctx.tors.get misses, and
// callReturnRange/joinCall silently answer top/.bot.
//
//   site 1: literal writes — analyzes the original items, then appends
//           and rebuilds program.items.
//   site 2: `i` is the return of `idv(v: k)` — an immediate impl, so the
//           index range needs callReturnRange → declFor → ctx.tors. k
//           joins [0,7] through the call, i ∈ [0,7], and g[i] (size 8)
//           must emit __koru_wide, never __koru_at.
//
// Value oracle: site 2 overwrites g[0..8) with 3i; rd reads them back,
// sum = 3 * (0+..+7) = 84.
import std/io
import std/grid

std/grid:new(g, size: 8) { v: 0[i64] }

for(0..4)
! each i
    |> std/grid:stored { g[@as(usize, @intCast(i))].v: @as(i64, @intCast(i)) * 3 }

pub tor idv { v: i64 } -> i64
idv -> v

for(0..8)
! each k
    |> idv(v: @as(i64, @intCast(k))): i
    |> std/grid:stored { g[@as(usize, @intCast(i))].v: @as(i64, @intCast(i)) * 3 }

pub tor rd { i: i64 } -> i64
rd = if(i >= 0)
| then -> g[@as(usize, @intCast(i))].v
| else -> 0

capture { s: 0[i64] }
! as s2 |> for(0..8)
    ! each k
        |> rd(i: @as(i64, @intCast(k))): v
        |> captured { s: s2.s + v }
| captured r |> std/io:print.ln("{{ r.s:d }}")
