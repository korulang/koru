// Pins the `switch` surface: scope-wide predicate dispatch with NO scrutinee.
// `switch()` walks its pattern-branch names in written order — each `[…]` name
// IS a guard expression over the whole ambient binding scope — and lowers to a
// first-match if/else-if cascade; `default` is the guardless close. This is
// the flat form of the nested `if | else |> if …` staircase (what the old scrutinee-cond could
// not express without a scrutinee and per-arm rebinding). Guards evaluate in
// written order and short-circuit: `line[0]` is only read where `line.len == 0`
// has already failed.
import std/io

pub tor classify-line { line: string, t: i64 } -> i64

classify-line = switch()
| [line.len == 0] -> 0
| [line[0] == '|'] -> 2 + t * 10
| [line[0] == '!'] -> 3 + t * 10
| [line[0] == ' ' or line[0] == '\t'] -> 4 + t * 10
| default -> 1 + t * 10

classify-line(line: "", t: 1): a |> std/io:print.ln("{{ a:d }}")
classify-line(line: "|x", t: 1): b |> std/io:print.ln("{{ b:d }}")
classify-line(line: "!x", t: 1): c |> std/io:print.ln("{{ c:d }}")
classify-line(line: " x", t: 1): d |> std/io:print.ln("{{ d:d }}")
classify-line(line: "zx", t: 1): e |> std/io:print.ln("{{ e:d }}")
