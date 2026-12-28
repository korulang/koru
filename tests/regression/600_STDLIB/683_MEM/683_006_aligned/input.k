import std/io
import std/mem

std/mem:alloc.aligned(size: 65, alignment: 64)
| ok b
    |> std/mem:read(block: b, index: 0): first
    |> std/mem:write(block: b, index: 64, value: 255)
    |> std/mem:read(block: b, index: 64): last
    |> std/mem:free(block: b)
    |> std/io:print.ln("{{ first:d }} {{ last:d }}")
| err e |> std/io:print.ln("{{ e:s }}")
