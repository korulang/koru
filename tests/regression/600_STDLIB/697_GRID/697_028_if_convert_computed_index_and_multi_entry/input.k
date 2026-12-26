// PINS: if-conversion reaches COMPUTED indices and MULTI-entry `stored`
// blocks, and refuses what it cannot prove.
//
// Two proof channels make a computed index hoistable. RANGE: the emitter
// bounds the index expression's own arithmetic — `i & 7` is [0,7] for
// every i64, `@mod(i, 4)` is [0,3], `@min`/`@max` clamp, `+`/`-` shift a
// proven range by a literal — so the select-store's unconditional
// `__koru_at` cannot trap on any path. COND: the `if` condition's own
// always-evaluated spine already ran `__koru_at(<same index>)` on a grid
// no larger than the write's, so the bounds trap already fired before the
// select-store could add one. Anything else — a bare variable, a lazy
// `or`/`and`/`orelse`/`catch` tail, an `if`/`switch` expr — stays
// conditional.
//
// A multi-entry `stored` block minted ONE handler whose call-site args
// all evaluate eagerly before any store — pre-state semantics a later
// line's rhs relies on (697_007's swap pair). Lazy prongs cannot
// reproduce that, so each line's rhs is captured into an arm-conditional
// temp — `if (c) { t = rhs }`, in line order — and the select group then
// commits in line order. eswap's else-arm pins the flipped-guard form.
//
// risky is the honest negative: `g[i]` has no proof, so the write must
// stay conditional — risky(i: 10, c: -1) would panic if the lvalue's
// `__koru_at` ran on the untaken path.
import std/io
import std/grid

std/grid:new(g, size: 8) { v: 0[i64] }
std/grid:new(h, size: 4) { v: 0[i64] }

pub tor maskw { i: i64 }
maskw = if(i >= 0)
| then
    |> std/grid:stored { g[i & 7].v: i }
| else
    |> std/grid:stored { h[0].v: -1 }

pub tor modw { i: i64 }
modw = if(i >= 0)
| then
    |> std/grid:stored { h[@mod(i, 4)].v: i * 10 }
| else
    |> std/grid:stored { h[2].v: -2 }

pub tor clampw { i: i64 }
clampw = if(i >= 0)
| then
    |> std/grid:stored { g[@min(@max(i & 15, 0), 7)].v: i + 1 }
| else
    |> std/grid:stored { h[3].v: -3 }

pub tor shiftw { i: i64 }
shiftw = if(i >= 0)
| then
    |> std/grid:stored { g[(i & 3) + 4].v: i * 2 }
| else
    |> std/grid:stored { h[1].v: -4 }

pub tor condw { i: i64 }
condw = if(g[i & 7].v > 50)
| then
    |> std/grid:stored { g[i & 7].v: g[i & 7].v + 1 }
| else
    |> std/grid:stored { h[1].v: 0 }

pub tor swapw { i: i64 }
swapw = if(i == 1)
| then
    |> std/grid:stored { g[0].v: g[1].v + 100, g[1].v: g[0].v + 1 }
| else
    |> std/grid:stored { g[2].v: 5 }

pub tor eswap { i: i64 }
eswap = if(i == 2)
| then
    |> std/grid:stored { g[7].v: 1 }
| else
    |> std/grid:stored { g[5].v: g[6].v + 7, g[6].v: 3 }

pub tor risky { i: i64, c: i64 }
risky = if(c > 0)
| then
    |> std/grid:stored { g[i].v: i + 1 }
| else
    |> std/grid:stored { h[2].v: 0 }

maskw(i: 3)
|> maskw(i: 9)
|> maskw(i: -1)
|> modw(i: 5)
|> modw(i: 13)
|> clampw(i: 20)
|> clampw(i: -1)
|> shiftw(i: 6)
|> shiftw(i: -1)
|> swapw(i: 1)
|> swapw(i: 0)
|> eswap(i: 2)
|> eswap(i: 9)
|> condw(i: 0)
|> condw(i: 3)
|> risky(i: 10, c: -1)
|> risky(i: 3, c: 5)
|> std/io:print.ln("g={{ g[0].v:d }} {{ g[1].v:d }} {{ g[2].v:d }} {{ g[3].v:d }} {{ g[4].v:d }} {{ g[5].v:d }} {{ g[6].v:d }} {{ g[7].v:d }} h={{ h[0].v:d }} {{ h[1].v:d }} {{ h[2].v:d }} {{ h[3].v:d }}")
