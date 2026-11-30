// Pins std/parser:lit decoding Koru string escapes: lit("\n") is one
// newline byte, the same byte the input string's `\n` escape carries. The
// parse must consume the whole input, so acceptance proves the literal was
// not treated as the two bytes backslash+`n`.
import std/parser
import std/io

std/parser:grammar(lines)
! line l |> std/parser:match(l)
    | `a` x |> std/parser:lit("\n") |> std/parser:lit("b") -> x

std/parser:parse("a\nb", grammar: lines)
| line { leaf } |> std/io:print.ln("ok {{ leaf:s }}")
| parse-error { line, col, expected, found } |> std/io:print.ln("err {{ line:d }}:{{ col:d }} expected {{ expected:s }} found {{ found:s }}")
