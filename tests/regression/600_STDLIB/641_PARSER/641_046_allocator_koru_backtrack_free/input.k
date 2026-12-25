// Pins allocator: koru across PEG backtracking: a tail that fails after
// allocating must discharge its per-tail temps (pattern-head leaf, sub
// results), a rule head shared across a group's tails must survive sibling
// retries, and a rule head whose every tail fails must be swept at group
// level. The Debug leak check at exit is the assertion — "ab:Y" exercises
// the success path with two failed tails behind it.
import std/parser
import std/io

std/parser:grammar(bt)
! top t |> std/parser:match(t)
    | pair a |> std/parser:lit("Z") -> a
    | pair a |> std/parser:lit("Y") -> a
! pair p |> std/parser:match(p)
    | `ab` k |> std/parser:lit("=") -> k
    | `ab` k |> std/parser:lit(":") -> k

std/parser:parse("ab:Y", grammar: bt, allocator: koru)
| top v |> std/io:print.ln("{{ v.tag:s }}")
    |> std/parser:free(v): _
| parse-error { line, col, expected, found } |> std/io:print.ln("ERR {{ line:d }}:{{ col:d }} {{ expected:s }} / {{ found:s }}")
