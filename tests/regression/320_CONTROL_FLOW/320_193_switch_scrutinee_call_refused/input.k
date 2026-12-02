// Pins: a call inside the `switch(<expr>)` scrutinee is refused at the
// transform. The `expr: ?Expression` field routes the argument through the
// quoting-proc exemption in the purity wall (switch is not a `|template|`
// proc), so the transform's own textContainsCall pass is the only judge —
// same rule as 320_192, on the scrutinee text itself.
import std/io

pub tor bump { x: i64 } -> i64
bump -> x + 1

pub tor probe { y: i64 } -> i64
probe = switch(bump(y))
| `.x > 0` -> 1
| default -> 0
