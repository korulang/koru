// Mirror 641_043. The imported parse site owns the tree and its cleanup.
import std/parser
import std/io

std/parser:grammar(nums)
! value v |> std/parser:match(v)
    | `-?[0-9]+` n -> n
    | array a -> a
! array a |> std/parser:match(a)
    | `\[` _ |> std/parser:sub(value): v |> std/parser:lit("]") -> v

pub tor run {}
run = std/parser:parse("[7]", grammar: nums, allocator: koru)
| value v |> std/io:print.ln("{{ v.tag:s }} {{ v.start:d }}..{{ v.end:d }}")
    |> std/parser:free(v): _
| parse-error { line, col, expected, found } |> std/io:print.ln("ERR {{ line:d }}:{{ col:d }} {{ expected:s }} / {{ found:s }}")
