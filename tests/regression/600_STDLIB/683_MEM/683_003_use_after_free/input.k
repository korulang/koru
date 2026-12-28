import std/io
import std/mem

std/mem:alloc(size: 8)
| ok b |> std/mem:free(block: b) |> std/mem:len(block: b): n |> std/io:print.ln("{{ n:d }}")
| err e |> std/io:print.ln("{{ e:s }}")
