import std/io
import std/mem

std/mem:alloc(size: 32)
| ok b
    |> std/mem:write(block: b, index: 31, value: 42)
    |> std/mem:read(block: b, index: 31): v
    |> std/mem:len(block: b): n
    |> std/mem:free(block: b)
    |> std/io:print.ln("{{ n:d }} {{ v:d }}")
| err e |> std/io:print.ln("{{ e:s }}")
