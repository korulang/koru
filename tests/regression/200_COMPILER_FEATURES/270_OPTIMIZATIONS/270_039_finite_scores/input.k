import std/io

pub tor pick { key: i64 } -> string

pick = if(key == 0)
| then -> "abc"
| else |> if(key == 1)
    | then -> "ba"
    | else -> "xx"

pub tor contains { text: string } -> i64

contains = capture { hit: 0[i64] }
! as cell |> for(text)
    ! each byte |> captured { hit: @max(cell.hit, @intFromBool(byte == 'a')) }
| captured result -> result.hit

pub tor begins { text: string } -> i64

begins = if(text[0] == 'b')
| then -> 1
| else -> 0

pub tor cost { text: string } -> i64

cost = contains(text): x |> begins(text): y -> @as(i64, @intCast(text.len)) + x * 5 + y * 2

capture { seed: 3[i64] }
! as state |> for(0..1)
    ! each idx |> captured { seed: state.seed + @as(i64, @intCast(idx)) }
| captured r |> capture { total: -7[i64] }
    ! as a |> for(0..37)
        ! each i |> pick(key: @rem(@rem(@rem((r.seed + @as(i64, @intCast(i))) * 7, 101) * 7, 101), 4)): item |> cost(text: item): n |> captured { total: a.total + n }
    | captured result |> std/io:print.ln("{{ result.total:d }}")
