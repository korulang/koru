// PINS: an `if` whose arms LEAD with `std/grid:stored` writes emits each
// write as an unconditional select-store — `cell = if (c) (rhs) else cell`
// — instead of a data-dependent branch around the write handler. LLVM
// if-converts the select (this is the scimark_montecarlo counter idiom,
// 32.5ms -> 12.7ms vs clang's 11.4ms on xu-crosslang).
//
// The pin is SEMANTIC, not shape: every ordering the transform rewrites
// must still compute each arm's own answer. Only SINGLE-entry `stored`
// blocks convert (a multi-entry block's args evaluate eagerly — pre-state
// — which per-line selects cannot reproduce); pick's two-entry then-arm
// deliberately stays on the conditional path while its single-entry
// else-arm converts, so the test covers both emissions at once.
//   bump — counter idiom: then-arm increments, else-arm writes a marker.
//   pick — select idiom: both arms write the SAME cell different values,
//          and a second cell only the then-arm touches.
//   see  — write-then-read: the second write's rhs reads the cell the
//          first write just stored; hoisted order must preserve it.
import std/io
import std/grid

std/grid:new(g, size: 4) { v: 0[i64] }
std/grid:new(h, size: 4) { v: 0[i64] }

pub tor bump { c: i64 }
bump = if(c > 0)
| then
    |> std/grid:stored { g[0].v: g[0].v + 1 }
| else
    |> std/grid:stored { h[1].v: 77 }

pub tor pick { c: i64 }
pick = if(c == 0)
| then
    |> std/grid:stored { g[1].v: 42, g[2].v: 9 }
| else
    |> std/grid:stored { g[1].v: c + 100 }

pub tor see { c: i64 }
see = if(c < 0)
| then
    |> std/grid:stored { g[3].v: 55 }
    |> std/grid:stored { h[0].v: g[3].v }
| else
    |> std/grid:stored { g[3].v: 66 }
    |> std/grid:stored { h[0].v: g[3].v }

bump(c: -1)
|> bump(c: 5)
|> bump(c: 0)
|> pick(c: 0)
|> pick(c: 7)
|> see(c: -2)
|> see(c: 3)
|> std/io:print.ln("g={{ g[0].v:d }} {{ g[1].v:d }} {{ g[2].v:d }} {{ g[3].v:d }} h={{ h[0].v:d }} {{ h[1].v:d }}")
