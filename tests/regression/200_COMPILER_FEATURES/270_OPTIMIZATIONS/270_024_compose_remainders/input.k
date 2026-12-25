// The last input fits the original products but overflows a naive x * 49.
import std/io

pub tor step { x: i64 } -> i64
step -> @rem(x * 7, 19)

pub tor twice { n: i64 } -> i64
twice = step(x: n): a |> step(x: a): b -> b

twice(n: 5): p |> twice(n: -5): q |> twice(n: 200000000000000000): r |> std/io:print.ln("{{ p:d }} {{ q:d }} {{ r:d }}")
