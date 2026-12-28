import std/io

// At divisor 3, 1 + 5 is exactly twice the divisor. Later iterations
// exercise zero and one subtraction. The other seeds require signed
// remainder and more than two reductions respectively.
capture { value: 1[i64], debt: -17[i64], large: 100[i64] }
! as state |> for(3..16)
    ! each divisor |> captured { value: @rem(state.value + 5, @as(i64, @intCast(divisor))), debt: @rem(state.debt + 0, @as(i64, @intCast(divisor))), large: @rem(state.large + 0, @as(i64, @intCast(divisor))) }
| captured result |> std/io:print.ln("{{ result.value:d }} {{ result.debt:d }} {{ result.large:d }}")
