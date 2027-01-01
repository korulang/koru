import std/io
import std/tree
std/tree:node(Pair) { a: u64, b: u64 }
pub tor pair { a: u64, b: u64 } -> Pair
pair -> { a, b }
pub tor add { x: u64, y: u64 } -> u64
add -> x + y
pub tor sum { p: Pair, q: Pair, r: Pair } -> u64
sum = add(x: p.a, y: q.b): t
    |> add(x: t, y: r.a): u -> u
pub tor loop { p: Pair, q: Pair, r: Pair, n: u64 } -> u64
loop = if(n > 0)
| then |> loop(p, q, r, n: n - 1): v -> v
| else -> p.a + q.b + r.a
pair(a: 1, b: 2): p
    |> pair(a: 3, b: 4): q
    |> pair(a: 5, b: 6): r
    |> sum(p, q, r): _
    |> loop(p, q, r, n: 2): _
    |> sum(p, q, r): s
    |> loop(p, q, r, n: 3): t
    |> std/io:print.ln("{{ s:d }} {{ t:d }}")
