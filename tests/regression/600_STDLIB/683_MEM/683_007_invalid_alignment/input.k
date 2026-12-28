import std/io
import std/mem

std/mem:alloc.aligned(size: 65, alignment: 3)
| ok b |> std/mem:free(block: b) |> std/io:print.ln("unexpected allocation")
| err e |> std/io:print.ln("{{ e:s }}")
