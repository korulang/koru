// Pins discharge of a PARTIALLY-matched tree: `num` matches the "123"
// prefix of "123abc", so the parse succeeds structurally but fails the
// end-of-input gate and lands on parse-error. The built tree must be
// freed on that path — under `allocator: koru` a survivor trips the
// Debug leak check at exit.
import std/parser
import std/io

std/parser:grammar(prefix)
! value v |> std/parser:match(v)
    | `[0-9]+` n -> n

std/parser:parse("123abc", grammar: prefix, allocator: koru)
| value v |> std/io:print.ln("got {{ v.tag:s }}")
    |> std/parser:free(v): _
| parse-error { line, col, expected, found } |> std/io:print.ln("ERR {{ line:d }}:{{ col:d }} {{ expected:s }} / {{ found:s }}")
