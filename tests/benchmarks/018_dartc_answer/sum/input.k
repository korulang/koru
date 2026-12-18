import std/args
import std/string
import std/io
import std/control

std/args:get(index: 1)
| arg a |> std/string:parse-int(s: a)
    | ok v0 |> capture { value: v0 }
        ! as acc |> for(0..4000000)
            ! each i |> captured { value: (((acc.value * 31) & 2147483647) + @as(i64, @intCast(i))) & 2147483647 }
        | captured result |> std/io:print.ln("{{ result.value:d }}")
    | err _ |> std/io:print.ln("err")
| out-of-bounds |> std/io:print.ln("oob")
