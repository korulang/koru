import std/io

// The first addition equals the divisor. Later stretches end at a
// reduction or run out of iterations before the next reduction.
capture { value: 4[i64] }
! as state |> for(9..129)
    ! each j |> captured { value: @rem(state.value + 5, @as(i64, @intCast(j))) }
| captured result |> std/io:print.ln("{{ result.value:d }}")
