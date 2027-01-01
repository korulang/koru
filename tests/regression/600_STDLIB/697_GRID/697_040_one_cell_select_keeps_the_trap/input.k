// PINS: the single bounds check of 697_039 still traps, and names the grid of
// the arm that ran. `small` has 2 cells; index 6 is legal only in `big`.
import std/io
import std/grid

std/grid:new(cur, size: 2) { v: 0[i64] }
std/grid:new(big, size: 8) { v: 0[i64] }
std/grid:new(small, size: 2) { v: 0[i64] }

pub tor pick { c: i64, i: i64 }
pick = if(c == 0)
| then
    |> std/grid:stored { cur[0].v: big[@as(usize, @intCast(i))].v }
| else
    |> std/grid:stored { cur[0].v: small[@as(usize, @intCast(i))].v }

pick(c: 0, i: 6)
|> std/io:print.ln("before {{ cur[0].v:d }}")
|> pick(c: 1, i: 6)
|> std/io:print.ln("unreachable")
