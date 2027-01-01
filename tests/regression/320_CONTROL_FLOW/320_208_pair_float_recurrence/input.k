// Both assignments use the old x and y. Check empty, odd and even trips.
import std/io

pub tor step { n: i64, x: f64, y: f64 } -> i64
step = if(n > 0)
| then |> step(n: n - 1, x: x + y, y: x - y): r -> r
| else -> @as(i64, @intFromFloat(x * 100.0 + y))

pub tor single { n: i64, x: f64, y: f64 } -> i64
single = if(n > 0)
| then |> single(n: n - 1, x: x + y, y): r -> r
| else -> @as(i64, @intFromFloat(x))

step(n: 0, x: 3.0, y: 1.0): a
    |> step(n: 1, x: 3.0, y: 1.0): b
    |> step(n: 2, x: 3.0, y: 1.0): c
    |> step(n: 5, x: 3.0, y: 1.0): d
    |> single(n: 5, x: 3.0, y: 1.0): e
    |> std/io:print.ln("{{ a:d }} {{ b:d }} {{ c:d }} {{ d:d }} {{ e:d }}")
