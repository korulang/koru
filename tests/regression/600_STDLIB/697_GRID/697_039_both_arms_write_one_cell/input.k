// PINS: an `if` whose two arms write the SAME cell emits ONE store of one
// select. When both values are checked grid reads, the select picks index,
// size and column first, so there is one bounds check and one load instead
// of a trap inside each prong (which LLVM must branch around).
//
// The oracle covers what that rewrite could get wrong: which arm wins, two
// grids of different size where the losing arm's index is out of range, two
// different indices, two element types, and a value that is not a read.
// `cur[1]` stays 0 and only hides the indices from the range pass, which
// would otherwise drop the checks this pins.
import std/io
import std/grid

std/grid:new(cur, size: 2) { v: 0[i64] }
std/grid:new(big, size: 8) { v: 0[i64] }
std/grid:new(small, size: 2) { v: 0[i64] }
std/grid:new(byte, size: 4) { v: 0[u8] }

std/grid:stored { big[1].v: 11, big[6].v: 66, small[1].v: 21, byte[3].v: 7 }

// Same index text, different sizes: i = 6 is only legal in `big`.
pub tor same { c: i64, i: i64 }
same = if(c == 0)
| then
    |> std/grid:stored { cur[0].v: big[@as(usize, @intCast(i))].v }
| else
    |> std/grid:stored { cur[0].v: small[@as(usize, @intCast(i))].v }

// Different indices: only the chosen one may be evaluated or checked.
pub tor each-own { c: i64, i: i64, j: i64 }
each-own = if(c == 0)
| then
    |> std/grid:stored { cur[0].v: big[@as(usize, @intCast(i))].v }
| else
    |> std/grid:stored { cur[0].v: small[@as(usize, @intCast(j))].v }

// Element types differ, so the columns cannot share a pointer.
pub tor widths { c: i64, i: i64 }
widths = if(c == 0)
| then
    |> std/grid:stored { cur[0].v: byte[@as(usize, @intCast(i))].v }
| else
    |> std/grid:stored { cur[0].v: small[@as(usize, @intCast(i))].v }

pub tor plain { c: i64, i: i64 }
plain = if(c == 0)
| then
    |> std/grid:stored { cur[0].v: i + 1 }
| else
    |> std/grid:stored { cur[0].v: small[@as(usize, @intCast(i))].v }

same(c: 0, i: cur[1].v + 6)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> same(c: 1, i: cur[1].v + 1)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> each-own(c: 0, i: cur[1].v + 1, j: cur[1].v + 99)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> each-own(c: 1, i: cur[1].v - 5, j: cur[1].v + 1)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> widths(c: 0, i: cur[1].v + 3)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> widths(c: 1, i: cur[1].v + 1)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> plain(c: 0, i: cur[1].v + 40)
|> std/io:print.ln("{{ cur[0].v:d }}")
|> plain(c: 1, i: cur[1].v + 1)
|> std/io:print.ln("{{ cur[0].v:d }}")
