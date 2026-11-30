// Pins the successful parse-tree evidence surface: rule nodes are traversable
// (tag/kids) and every node carries the exact byte span it consumed, including
// terminal leaves. `[[7]]` nests value(array(value(array(value(7))))).
import std/parser
import std/io

std/parser:grammar(nums)
! value v |> std/parser:match(v)
    | `-?[0-9]+` n -> n
    | array a -> a
! array a |> std/parser:match(a)
    | `\[` _ |> std/parser:sub(value): v |> std/parser:lit("]") -> v

std/parser:parse("[[7]]", grammar: nums)
| value { tag, kids, start, end } |> if(tag == "value" and start == 0 and end == 5 and kids.len == 1 and kids[0].tag == "array" and kids[0].start == 0 and kids[0].end == 5 and kids[0].kids.len == 1 and kids[0].kids[0].start == 1 and kids[0].kids[0].end == 4 and kids[0].kids[0].kids[0].kids[0].kids[0].text == "7" and kids[0].kids[0].kids[0].kids[0].kids[0].start == 2 and kids[0].kids[0].kids[0].kids[0].kids[0].end == 3)
    | then |> std/io:print.ln("tree-spans root={{ tag:s }} {{ start:d }}..{{ end:d }} array={{ kids[0].start:d }}..{{ kids[0].end:d }} leaf={{ kids[0].kids[0].kids[0].kids[0].kids[0].text:s }} {{ kids[0].kids[0].kids[0].kids[0].kids[0].start:d }}..{{ kids[0].kids[0].kids[0].kids[0].kids[0].end:d }}")
    | else |> std/io:print.ln("wrong-tree-spans root={{ tag:s }} {{ start:d }}..{{ end:d }} kids={{ kids.len:d }}")
| parse-error { line, col, expected, found } |> std/io:print.ln("err {{ line:d }}:{{ col:d }} {{ expected:s }} {{ found:s }}")
