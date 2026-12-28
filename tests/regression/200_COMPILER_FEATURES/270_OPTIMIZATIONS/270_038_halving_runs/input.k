import std/io

pub tor countSteps { n: i64 } -> i64

countSteps = if(n == 1)
| then -> 0
| else |> if(@rem(n, 2) == 0)
    | then |> countSteps(n: @divTrunc(n, 2)): v -> 1 + v
    | else |> countSteps(n: 3 * n + 1): v -> 1 + v

countSteps(n: 1): a
|> countSteps(n: 6): b
|> countSteps(n: 27): c
|> countSteps(n: 4611686018427387904): d
|> std/io:print.ln("{{ a:d }} {{ b:d }} {{ c:d }} {{ d:d }}")
