// Pins: `switch(<expr>)` prepends the scrutinee's source text to every
// non-default arm's guard before lowering; `switch()` is the empty-prefix
// case (320_190). The glue is textual — `.len`/`[0]`-leading guards land as
// `line.len`/`line[0]` by concatenation, not by any shorthand rule, and
// guards still see the whole ambient scope (`line[0]` mid-guard stays valid).
import std/io

pub tor classify-line { line: string, t: i64 } -> i64

classify-line = switch(line)
| `.len == 0` -> 0
| `[0] == '|'` -> 2 + t * 10
| `[0] == '!'` -> 3 + t * 10
| `[0] == ' ' or line[0] == '\t'` -> 4 + t * 10
| default -> 1 + t * 10

classify-line(line: "", t: 1): a |> std/io:print.ln("{{ a:d }}")
classify-line(line: "|x", t: 1): b |> std/io:print.ln("{{ b:d }}")
classify-line(line: "!x", t: 1): c |> std/io:print.ln("{{ c:d }}")
classify-line(line: " x", t: 1): d |> std/io:print.ln("{{ d:d }}")
classify-line(line: "zx", t: 1): e |> std/io:print.ln("{{ e:d }}")
