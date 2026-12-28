import std/io
import std/mem

std/mem:alloc(size: 8)
| ok b |> std/mem:free(block: b) |> std/mem:free(block: b)
| err e |> std/io:print.ln("{{ e:s }}")
