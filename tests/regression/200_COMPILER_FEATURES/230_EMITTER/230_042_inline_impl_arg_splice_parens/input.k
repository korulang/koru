// PINS: a bare-return tor inlined at an if-arm / pipeline-step call site
// splices each call arg into the callee's `-> expr` TEXTUALLY — the arg
// must land parenthesized or a compound arg rebinds under the body's
// operators (`dbl -> n * 2` called `dbl(n: 3 * n + 1)` emitted
// `3 * n + 1 * 2` = 3n+2, not (3n+1)*2 = 6n+2 — measured 17 for n=5 where
// 32 was owed).
//
//   pick — compound `a + b` arg into a `*` body, inside an if arm.
//   chain — compound `a - b` arg into a `*` body, pipeline-step position.
//   half — call-shaped arg (`@divTrunc`) stays correct under the parens.
import std/io

pub tor dbl { n: i64 } -> i64
dbl -> n * 2

pub tor pick { n: i64 } -> i64

pick = if(@rem(n, 2) == 0)
| then -> 0
| else |> dbl(n: 3 * n + 1): v -> v

pub tor chain { n: i64 } -> i64
chain = pick(n): p |> dbl(n: p - 1): q -> q

pub tor half { n: i64 } -> i64

half = if(@rem(n, 2) == 0)
| then -> 0
| else |> dbl(n: @divTrunc(n, 2)): v -> v

pick(n: 5): a |> std/io:print.ln("{{ a:d }}")
|> chain(n: 10): b |> std/io:print.ln("{{ b:d }}")
|> half(n: 7): c |> std/io:print.ln("{{ c:d }}")
