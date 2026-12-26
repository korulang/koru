// PINS: the negative direction for mutual-frame range flow — the SAME
// lb/iflb1 cycle, but mid is computed from an OPAQUE param `w` fed by
// grid reads. w joins `top`, so @divTrunc(lo + hi + w, 2) is `top`,
// mid is unproven, and the g[mid] read must KEEP its __koru_at floor
// even though the runtime value (w = 0) keeps every access in range.
//
// The literal g[0] reads that feed w DO prove and must drop the floor —
// the pin checks both spellings in one file, same discipline as
// 697_030_unproven_index_keeps_floor.
//
// The value oracle is identical to the positive pin: w = 0 at runtime,
// so lb returns the same answers -> 21.
import std/io
import std/grid

std/grid:new(g, size: 16) { v: 0[i64] }

pub tor idv { v: i64 } -> i64
idv -> v

for(0..16)
! each i
    |> std/grid:stored { g[@as(usize, @intCast(i))].v: @as(i64, @intCast(i)) * 2 }

// lower_bound with an opaque perturbation: mid = (lo + hi + w) / 2
pub tor lb { lo: i64, hi: i64, v: i64, w: i64 } -> i64
lb = if(lo >= hi)
| then -> lo
| else
    |> idv(v: @divTrunc(lo + hi + w, 2)): mid
    |> idv(v: g[@as(usize, @intCast(mid))].v): av
    |> iflb1(lo, hi, v, mid, av, w): r -> r

pub tor iflb1 { lo: i64, hi: i64, v: i64, mid: i64, av: i64, w: i64 } -> i64
iflb1 = if(av < v)
| then
    |> lb(lo: mid + 1, hi, v, w): r -> r
| else
    |> lb(lo, hi: mid, v, w): r -> r

lb(lo: 0, hi: 16, v: 10, w: g[@as(usize, @intCast(0))].v - g[@as(usize, @intCast(0))].v): a
|> lb(lo: 0, hi: 16, v: 0, w: g[@as(usize, @intCast(0))].v - g[@as(usize, @intCast(0))].v): b
|> lb(lo: 0, hi: 16, v: 31, w: g[@as(usize, @intCast(0))].v - g[@as(usize, @intCast(0))].v): c
|> std/io:print.ln("{{ a + b + c:d }}")
