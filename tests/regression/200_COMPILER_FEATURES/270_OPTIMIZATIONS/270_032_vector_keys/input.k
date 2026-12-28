import std/io

pub tor pick { key: i64 } -> string

pick = if(key == 0)
| then -> "a"
| else |> if(key == 1)
    | then -> "ab"
    | else |> if(key == 2)
        | then -> "abc"
        | else -> "abcd"

pub tor size { text: string } -> i64

size = if(text.len == 1)
| then -> 1
| else -> @as(i64, @intCast(text.len))

capture { seed: 3[i64] }
! as state |> for(0..1)
    ! each idx |> captured { seed: state.seed + @as(i64, @intCast(idx)) }
| captured r |> capture { total: 0[i64] }
    ! as a |> for(0..37)
        ! each i |> pick(key: @rem(@rem(@rem((r.seed + @as(i64, @intCast(i))) * 7, 101) * 7, 101), 4)): text |> size(text): n |> captured { total: @rem(a.total * 11 + n, 1000003) }
    | captured result |> std/io:print.ln("{{ result.total:d }}")
