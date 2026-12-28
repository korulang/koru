import std/io

pub tor sum7 { n: i64 } -> i64

sum7 = if(n < 7)
| then -> n
| else |> sum7(n: @divTrunc(n, 7)): v -> @rem(n, 7) + v

capture { acc: -11[i64] }
! as a |> for(41..358)
    ! each i |> sum7(n: @as(i64, @intCast(i))): d |> captured { acc: a.acc + d }
| captured r |> std/io:print.ln("{{ r.acc:d }}")
