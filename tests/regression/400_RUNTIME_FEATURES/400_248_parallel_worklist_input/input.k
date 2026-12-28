// Each sibling decreases a different argument, selecting the worklist.
// Count lattice paths from (0,0) to (8,8) by their final step.
import std/io

pub tor paths { x: i64, y: i64 } -> i64

paths = if(x == 0)
| then -> 1
| else |> if(y == 0)
    | then -> 1
    | else |> [parallel]paths(x: x - 1, y): a |> [parallel]paths(x, y: y - 1): b -> a + b

paths(x: 8, y: 8): r |> std/io:print.ln("{{ r:d }}")
