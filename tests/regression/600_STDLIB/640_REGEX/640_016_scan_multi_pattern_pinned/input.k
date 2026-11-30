// Multi-pattern scan: each step chooses the leftmost next occurrence across
// all effect patterns, then fires that pattern's branch. On `"a12"` the word
// at byte 0 wins before the digits at byte 1; both branches fire once before
// `done`.
import std/io
import std/regex

std/regex:scan(input: "a12")
! `[a-z]+` w |> std/io:print.ln("w={{ w:s }}")
! `[0-9]+` n |> std/io:print.ln("n={{ n:s }}")
| done |> std/io:print.ln("done")
