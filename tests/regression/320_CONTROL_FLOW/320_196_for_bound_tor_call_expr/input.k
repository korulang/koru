// Pins: a `for` range bound must be a name/simple expr — a tor CALL in
// bound position refuses KORU104 "calls are not expressions". Here the
// wording is accurate (a real call sits in the bound); the sibling pin
// 320_195 fires the same diagnostic on an `if`-expression, where the
// proximate cause is `if` being a flow construct, not an expression —
// the message names the wrong culprit. Pair = the wording nit.
import std/io
pub tor cnt-of { p: i64 } -> i64
cnt-of -> p * 2
for(0..cnt-of(p: 3)) ! each i |> std/io:print.ln("{{ i:d }}")
