import std/io

pub tor tree { n: i64, x: i64, y: i64 } -> i64

tree = if(n == 0)
| then -> x * 10 + y
| else |> tree(n: n - 1, x: y, y: x): a |> tree(n: n - 1, x: y, y: x): b -> a + b

tree(n: 3, x: 2, y: 7): r |> std/io:print.ln("{{ r:d }}")
