// `switch` is multi-way DISPATCH (320_190), and dispatch is EXCLUSIVE: the arm
// whose guard matches runs, and no other one does.
//
// This program is the smallest shape that can tell the difference. Both guards
// are true of x=5 (`x > 1` and `x > 0`); exclusive dispatch prints only "first".
// A lowering that fell through — N sibling blocks instead of an if/else-if
// cascade — would print both.
//
// EFFECT-position arms (`|>`) are the ones that can tell: a value arm returns,
// so it stops the fall-through by accident whatever the lowering is.
//
// NOT covered here: guards that read STORE state (`s.v == 1`) — store field
// access is not plain Zig field access, so it does not survive the guard's
// text lowering. That is the guard-expressiveness boundary of the text-splice
// path, unmeasured territory for a future lowering.
import std/io

tor check { x: i64 }
check = switch()
| [x > 1] |> std/io:print.ln("first")
| [x > 0] |> std/io:print.ln("second")

check(x: 5)
