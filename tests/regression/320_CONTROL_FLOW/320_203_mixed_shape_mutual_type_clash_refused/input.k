// PIN (Lane K param-promo, negative): a mixed-shape mutual SCC whose union
// frame cannot be built — `f` is i64 on la but bool on lb — must be REFUSED
// by the union-frame gate and fall back to ordinary calls. The program
// still has to produce the right answer; refusal is a missed fusion, never
// a miscompile. la(2): lb(1, f:true) -> la(0, f:1) -> 1.
import std/io

pub tor la { n: i64, f: i64 } -> i64

pub tor lb { n: i64, f: bool } -> i64

la = if(n <= 0)
| then -> f
| else |> lb(n: n - 1, f: f == 0): v -> v

lb = if(n <= 0)
| then -> n
| else |> la(n: n - 1, f: n): v -> v

la(n: 2, f: 0): r |> std/io:print.ln("{{ r:d }}")
