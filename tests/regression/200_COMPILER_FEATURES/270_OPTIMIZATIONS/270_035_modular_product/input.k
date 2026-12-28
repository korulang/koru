import std/io

capture { acc: 13[i64] }
! as a |> for(3..78)
    ! each i |> captured { acc: @rem(a.acc * @as(i64, @intCast(i)), 1009) }
| captured r |> std/io:print.ln("{{ r.acc:d }}")
