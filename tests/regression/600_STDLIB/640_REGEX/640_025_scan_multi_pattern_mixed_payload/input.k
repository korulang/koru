// Multi-pattern scan may mix capture-schema branches with groupless text
// branches: the winning branch alone decides which payload shape is spliced.
import std/io
import std/regex

std/regex:scan(input: "ab12")
! `(?<w>[a-z]+)` { w: string } |> std/io:print.ln("w={{ w:s }}")
! `[0-9]+` n |> std/io:print.ln("n={{ n:s }}")
| done |> std/io:print.ln("done")
