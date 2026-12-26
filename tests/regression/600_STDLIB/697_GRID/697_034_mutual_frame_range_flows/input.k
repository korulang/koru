// PINS: the mutual-frame half of range-through-state — inductive facts
// flow through TOR PARAMETERS across a mutual-recursion cycle, and the
// new @divTrunc interval rule keeps `mid` provable end to end.
//
//   lb(lo,hi,v) / iflb1(lo,hi,v,mid,av) are the algorithm_search shape:
//   mid = @divTrunc(lo + hi, 2), av = g[mid].v (a grid read — opaque),
//   then lb recurses on (mid+1,hi) or (lo,mid). The param accs join at
//   every call site until the fixpoint: lo/hi stay inside [0,16] because
//   every recursive arg is drawn from {lo, hi, mid, mid+1} and mid is
//   divTrunc-bounded by them. g[mid] inside lb must therefore emit
//   __koru_wide, never __koru_at — the same discharge the 131072-entry
//   bench proved at scale.
//
// The value oracle: g[i] = 2i. lb(0,16,10) = 5 (first idx with 2i>=10),
// lb(0,16,0) = 0, lb(0,16,31) = 16 (all values < 31, lo walks to hi).
// 5 + 0 + 16 = 21.
import std/io
import std/grid

std/grid:new(g, size: 16) { v: 0[i64] }

pub tor idv { v: i64 } -> i64
idv -> v

for(0..16)
! each i
    |> std/grid:stored { g[@as(usize, @intCast(i))].v: @as(i64, @intCast(i)) * 2 }

// lower_bound(v): first idx where g[idx]>=v, in [0,16)
pub tor lb { lo: i64, hi: i64, v: i64 } -> i64
lb = if(lo >= hi)
| then -> lo
| else
    |> idv(v: @divTrunc(lo + hi, 2)): mid
    |> idv(v: g[@as(usize, @intCast(mid))].v): av
    |> iflb1(lo, hi, v, mid, av): r -> r

pub tor iflb1 { lo: i64, hi: i64, v: i64, mid: i64, av: i64 } -> i64
iflb1 = if(av < v)
| then
    |> lb(lo: mid + 1, hi, v): r -> r
| else
    |> lb(lo, hi: mid, v): r -> r

lb(lo: 0, hi: 16, v: 10): a
|> lb(lo: 0, hi: 16, v: 0): b
|> lb(lo: 0, hi: 16, v: 31): c
|> std/io:print.ln("{{ a + b + c:d }}")
