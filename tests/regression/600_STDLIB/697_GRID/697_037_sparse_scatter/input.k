// A multi-column write reads the pre-state, including when both cells swap.
// A second write to an alias must restore the original value on a false arm.
// On the second step both writes are disabled. Reading row 77 would trap.
import std/io
import std/grid

std/grid:new(g, size: 4) { x: 0[i64], y: 0[i64], count: 0[i64] }

pub tor step { i: i64, j: i64 }
step = std/grid:stored { g[i].x: if (g[i].count < 1) g[j].y else g[i].x, g[i].y: if (g[i].count < 1) g[j].x else g[i].y, g[i].count: g[i].count + 1 }

pub tor alias { i: i64, j: i64 }
alias = std/grid:stored { g[i].x: 99, g[j].x: if (g[j].count == 0) 17 else g[j].x, g[j].y: if (g[j].count == 0) 42 else g[j].y }

// An else read at a different index is a copy, even for the same column.
pub tor copy { i: i64, j: i64 }
copy = std/grid:stored { g[i].x: if (g[i].count > 0) 55 else g[j].x, g[i].y: if (g[j].count == 0) 21 else g[i].y }

std/grid:stored { g[0].x: 3, g[0].y: 7 }
|> step(i: 0, j: 0)
|> step(i: 0, j: 77)
|> alias(i: 0, j: 0)
|> copy(i: 1, j: 0)
|> std/io:print.ln("{{ g[0].x:d }} {{ g[0].y:d }} {{ g[0].count:d }} {{ g[1].x:d }}")
