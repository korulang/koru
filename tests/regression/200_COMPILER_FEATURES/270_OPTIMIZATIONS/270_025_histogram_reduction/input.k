// Unequal weights, permuted report order, and a catch-all bucket.
import std/io
import std/string-map

pub tor step { x: i64 } -> i64
step -> @rem(x * 7, 19)

pub tor mix { base: i64, pos: i64 } -> i64
mix = step(x: base + pos): a |> step(x: a): b -> b

pub tor slot { x: i64 } -> i64
slot -> @rem(x, 3)

pub tor record { table: *std/string-map:Map_string_i64<map>, code: i64 }
record = if(code == 0)
| then |> std/string-map:get(m: table, k: "blue")
    | value n |> std/string-map:set(m: table, k: "blue", v: n + 1)
    | missing |> std/string-map:set(m: table, k: "blue", v: 1)
| else |> if(code == 1)
    | then |> std/string-map:get(m: table, k: "red")
        | value n |> std/string-map:set(m: table, k: "red", v: n + 1)
        | missing |> std/string-map:set(m: table, k: "red", v: 1)
    | else |> std/string-map:get(m: table, k: "green")
        | value n |> std/string-map:set(m: table, k: "green", v: n + 1)
        | missing |> std/string-map:set(m: table, k: "green", v: 1)

pub tor read-count { table: *std/string-map:Map_string_i64<map>, name: string } -> i64
read-count = std/string-map:get(m: table, k: name)
| value n -> n
| missing -> 0

std/string-map:new()
| map counts |> for(0..31)
    ! each j |> mix(base: 2, pos: @as(i64, @intCast(j))): h |> slot(x: h): s |> record(table: counts, code: s)
    | done |> read-count(table: counts, name: "green"): g |> read-count(table: counts, name: "red"): r |> read-count(table: counts, name: "blue"): b |> std/string-map:free(m: counts) |> std/io:print.ln("{{ 9 * g + 2 * r + 5 * b:d }}")
| err e |> std/io:print.ln("ERR {{ e:s }}")
