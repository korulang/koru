import std/io
import std/grid

std/grid:new(nodes, size: 63) { value: 0[i64] }

pub tor fill { pos: i64, depth: i64 } -> i64
fill = if(depth == 0)
| then |> [with]std/grid:stored { nodes[@as(usize, @intCast(pos))].value: pos + 1 }: _ -> pos
| else |> stored { nodes[@as(usize, @intCast(pos))].value: 0 }: _
    |> fill(pos: pos * 2 + 1, depth: depth - 1): _
    |> fill(pos: pos * 2 + 2, depth: depth - 1): _ -> pos

pub tor total { pos: i64 } -> i64
total = if(nodes[@as(usize, @intCast(pos))].value == 0)
| then |> total(pos: pos * 2 + 1): l |> total(pos: pos * 2 + 2): r -> l + r
| else -> nodes[@as(usize, @intCast(pos))].value

fill(pos: 0, depth: 5): _ |> total(pos: 0): result |> std/io:print.ln("{{ result:d }}")
