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

capture { total: 0[i64] }
! as a |> for(0..8)
    ! each i |> pick(key: @rem(@as(i64, @intCast(i)) - 4, 4)): text |> size(text): n |> captured { total: a.total + n }
| captured r |> capture { total: 0[i64] }
    ! as b |> for(0..40)
        ! each j |> pick(key: @rem(@as(i64, @intCast(j)), 32)): item |> size(text: item): len |> captured { total: b.total + len }
    | captured s |> std/io:print.ln("{{ r.total:d }} {{ s.total:d }}")
