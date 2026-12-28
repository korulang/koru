import std/io
import std/string

pub tor write-one { s: *std/string:String<instance>, text: string } -> i64
write-one = std/string:append(s, text)
    | ok -> 1
    | err _ -> 0

pub tor seed { n: i64 } -> i64
proc seed|zig { return n; }

pub tor pair { s: *std/string:String<instance> } -> i64
pair = seed(n: 0): x |> [parallel]write-one(s, text: "A"): a |> [parallel]write-one(s, text: "B"): b -> x + a + b

std/string:from-page(text: "")
    | ok h |> std/string:take(s: h): buf |> pair(s: buf): n |> std/io:print.ln("{{ n:d }} {{ buf.data:s }}") |> std/string:free(s: buf)
    | err _ |> _

pub tor local { text: string } -> i64
local = std/string:from-page(text: "")
    | ok h |> std/string:take(s: h): fresh |> std/string:append(s: fresh, text)
        | ok |> std/string:free(s: fresh) -> 1
        | err _ |> std/string:free(s: fresh) -> 0
    | err _ -> 0

pub tor separate { n: i64 } -> i64
separate = seed(n): x |> [parallel]local(text: "C"): a |> [parallel]local(text: "D"): b -> x + a + b

separate(n: 0): count |> std/io:print.ln("{{ count:d }}")
