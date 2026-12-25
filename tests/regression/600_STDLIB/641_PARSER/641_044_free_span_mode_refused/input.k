// Pins the std/parser:free span-mode refusal: a parse site that reads no
// tree field produces `{end, text}` spans and allocates nothing, so there is
// no tree to discharge — the transform must refuse with the teaching rather
// than emit a free of a value that was never allocated as a tree.
import std/parser
import std/io

std/parser:grammar(nums)
! value v |> std/parser:match(v)
    | `-?[0-9]+` n -> n

std/parser:parse("7", grammar: nums, allocator: koru)
| value v |> std/io:print.ln("{{ v.text:s }}")
    |> std/parser:free(v): _
| parse-error { line, col } |> std/io:print.ln("err {{ line:d }}:{{ col:d }}")
