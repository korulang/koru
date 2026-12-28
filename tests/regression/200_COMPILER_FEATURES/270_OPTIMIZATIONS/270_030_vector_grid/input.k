import std/io
import std/grid

std/grid:new(samples, size: 37) { value: 0[i64] }

pub tor step { x: i64 } -> i64
step -> @rem(x * 7, 101)

pub tor mix { seed: i64, pos: i64 } -> i64
mix = step(x: seed + pos): a |> step(x: a): b -> b

capture { seed: 3[i64] }
! as state |> for(0..37)
    ! each j |> mix(state.seed, pos: @as(i64, @intCast(j))): h |> std/grid:stored { samples[@as(usize, @intCast(j))].value: @rem(h, 13) }: _
  |> for(0..37)
    ! each j |> std/io:print.ln("{{ samples[@as(usize, @intCast(j))].value:d }}")
| captured result |> std/io:print.ln("{{ result.seed:d }}")
