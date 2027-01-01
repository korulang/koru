// A small outcome-driven scan. A non-tail sibling still needs its call frame.
import std/io
import std/grid
std/grid:new(outcome, size: 1) { last: 0[i64] }

pub tor classify { n: i64 } | stop | odd | even | last
classify = if(n <= 0)
| then => stop
| else |> if(n == 1)
    | then => last
    | else |> if(@rem(n, 2) == 0)
        | then => even
        | else => odd

pub tor scan { n: i64, sum: i64 } -> i64
scan = classify(n)
| stop |> std/grid:stored { outcome[0].last: sum } -> sum
| last |> scan(n: 0, sum: sum + 1): r -> r
| odd |> scan(n: n - 1, sum: sum + n): r -> r
| even |> scan(n: n - 1, sum): r -> r

pub tor mixed { n: i64 } -> i64
mixed = classify(n)
| stop |> std/grid:stored { outcome[0].last: n } -> 0
| last |> mixed(n: 0): r -> r
| odd |> mixed(n: n - 1): r -> r + 1
| even |> mixed(n: n - 1): r -> r

scan(n: 1000, sum: 0): s
    |> mixed(n: 10): m
    |> std/io:print.ln("{{ s:d }} {{ m:d }}")
