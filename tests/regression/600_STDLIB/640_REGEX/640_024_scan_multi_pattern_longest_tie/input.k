// Lexer disambiguation across patterns: the leftmost start wins; when two
// patterns start together the longest span wins; an exact length tie keeps
// branch order. `fnx` is therefore one identifier, while exact `fn` is the
// keyword branch even though the identifier pattern would also accept it.
import std/io
import std/regex

std/regex:scan(input: "fnx fn")
! `fn` k |> std/io:print.ln("key={{ k:s }}")
! `[a-z]+` w |> std/io:print.ln("word={{ w:s }}")
| done |> std/io:print.ln("done")
