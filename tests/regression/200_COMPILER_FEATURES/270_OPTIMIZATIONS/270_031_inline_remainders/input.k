import std/io

// Negative and large seeds must preserve the original signed computation.
// The last seed fits the first multiply but not the combined product.
capture { pos: 0[i64], neg: 0[i64], big: 0[i64], other: 0[i64] }
! as a |> for(0..3)
    ! each i |> captured { pos: a.pos + @rem(@rem((5 + @as(i64, @intCast(i))) * 7, 19) * 7, 19), neg: a.neg + @rem(@rem((@as(i64, @intCast(i)) - 5) * 7, 19) * 7, 19), big: a.big + @rem(@rem((200000000000000000 + @as(i64, @intCast(i))) * 7, 19) * 7, 19), other: a.other + @rem(@rem((5 + @as(i64, @intCast(i))) * 7, 19) * 7, 23) }
| captured r |> std/io:print.ln("{{ r.pos:d }} {{ r.neg:d }} {{ r.big:d }} {{ r.other:d }}")
