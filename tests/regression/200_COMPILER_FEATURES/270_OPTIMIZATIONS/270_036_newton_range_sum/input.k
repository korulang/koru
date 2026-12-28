import std/io

pub tor refine { n: i64, x: i64 } -> i64

refine = if(@divTrunc(x + @divTrunc(n, x), 2) >= x)
| then -> x
| else |> refine(n, x: @divTrunc(x + @divTrunc(n, x), 2)): v -> v

pub tor root { n: i64 } -> i64

root = if(n < 2)
| then -> n
| else |> refine(n, x: n): v -> v

capture { acc: -11[i64] }
! as a |> for(7..83)
    ! each i |> root(n: @as(i64, @intCast(i))): s |> captured { acc: a.acc + s }
| captured r |> std/io:print.ln("{{ r.acc:d }}")
