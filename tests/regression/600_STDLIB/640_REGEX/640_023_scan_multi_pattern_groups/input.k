// Multi-pattern scan with independent capture schemas: each firing branch gets
// the payload of the pattern that won that span, not a shared scan payload.
import std/io
import std/regex

std/regex:scan(input: "ab12cd7")
! `(?<w>[a-z]+)` { w: string } |> std/io:print.ln("w={{ w:s }}")
! `(?<n>[0-9]+)` { n: i64 } |> std/io:print.ln("n={{ n:d }}")
| done |> std/io:print.ln("done")
