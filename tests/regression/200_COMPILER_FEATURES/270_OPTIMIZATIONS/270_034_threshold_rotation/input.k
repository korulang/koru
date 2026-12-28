import std/io

capture { value: -57[i64] }
! as state |> for(3..104)
    ! each _ |> if(state.value < 17)
        | then |> captured { value: state.value + 7 }
        | else |> captured { value: state.value - 11 }
| captured result |> std/io:print.ln("{{ result.value:d }}")

capture { value: 53[i64] }
! as a |> for(4..83)
    ! each j |> if(a.value > @as(i64, @intCast(j)))
        | then |> captured { value: a.value - 3 }
        | else |> captured { value: a.value + 5 }
| captured r |> std/io:print.ln("{{ r.value:d }}")
