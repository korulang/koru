import std/io
import std/mem

std/mem:alloc(size: 0)
| ok b |> std/mem:len(block: b): n |> std/io:print.ln("{{ n:d }}")
| err e |> std/io:print.ln("{{ e:s }}")
