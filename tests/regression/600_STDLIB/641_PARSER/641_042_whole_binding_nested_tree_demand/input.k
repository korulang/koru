// Pins demand-driven parse-tree evidence through nested control flow: binding
// the whole success value as `v` and projecting `v.tag`/`v.start`/`v.end`
// inside the `then` arm must force tree mode just as destructuring does. The
// sibling parse sites are negative demand controls: `.text` alone remains a
// span read, and a recognizer that discards the value remains a recognizer.
// post.sh counts the emitted result shapes because runtime output is identical
// either way.
import std/parser
import std/io

std/parser:grammar(nums)
! value v |> std/parser:match(v)
    | `-?[0-9]+` n -> n

std/parser:parse("7", grammar: nums)
| value v |> if(v.text == "7")
    | then |> std/io:print.ln("tree {{ v.tag:s }} {{ v.start:d }}..{{ v.end:d }}")
    | else |> std/io:print.ln("wrong-tree")
| parse-error { line, col } |> std/io:print.ln("err {{ line:d }}:{{ col:d }}")

std/parser:parse("7", grammar: nums)
| value t |> if(t.text == "7")
    | then |> std/io:print.ln("text {{ t.text:s }}")
    | else |> std/io:print.ln("wrong-text")
| parse-error { line, col } |> std/io:print.ln("err {{ line:d }}:{{ col:d }}")

std/parser:parse("7", grammar: nums)
| value _ |> std/io:print.ln("recognized")
| parse-error { line, col } |> std/io:print.ln("err {{ line:d }}:{{ col:d }}")
