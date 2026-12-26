// PINS: the range pass's interprocedural half — a counted-for induction
// variable proven in range flows through a tor CALL into the callee's
// parameter, so grid accesses inside the callee drop the `__koru_at`
// floor.
//
//   for(0..8) ! each i |> std/grid:stored { g[i].v: i * 3 }
//   ... each k |> rd(i: k): v ...
//
// `for(0..8)` binds i/k to [0,7]; the stored site's index proves against
// size 8 directly, and `rd`'s `i` param joins the same [0,7] at the call
// site, so `g[i]` inside rd's arrow body proves too. Both spellings must
// emit `__koru_wide`, never `__koru_at`.
//
// The value oracle: g[i] = 3i for i in 0..8, sum = 3*28 = 84.
import std/io
import std/grid

std/grid:new(g, size: 8) { v: 0[i64] }

pub tor rd { i: i64 } -> i64
rd = if(i >= 0)
| then -> g[@as(usize, @intCast(i))].v
| else -> 0

for(0..8)
! each i
    |> std/grid:stored { g[@as(usize, @intCast(i))].v: @as(i64, @intCast(i)) * 3 }

capture { s: 0[i64] }
! as s2 |> for(0..8)
    ! each k
        |> rd(i: @as(i64, @intCast(k))): v
        |> captured { s: s2.s + v }
| captured r |> std/io:print.ln("{{ r.s:d }}")
