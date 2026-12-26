// PIN: plain-flow (non-inline) mutual-tail group members whose hops include
// the parser dead-result idiom — `m(args): _ |> <pure immediate tail>` —
// lowering to reassign+continue inside the combined dispatch loop. Group 1
// (pb/pc) has a non-literal member terminal, so pa's dead hop must stay a
// real call; group 2 (qa/qb/qc) shares the literal 0 on every terminal, so
// qa's head-position dead hop fuses. Both must produce identical output to
// unfused emission.
import std/io

pub tor ret0 {} -> i64
ret0 -> 0

pub tor idv { v: i64 } -> i64
idv -> v

pub tor pa { n: i64 } -> i64
pa = pb(n: n + 1): _
    |> ret0(): _ -> 0

pub tor pb { n: i64 } -> i64
pb = idv(v: n): m
    |> if(m >= 20)
        | then -> m
        | else
            |> pc(n: m + 7): q -> q

pub tor pc { n: i64 } -> i64
pc = idv(v: n - 3): m
    |> pb(n: m): q -> q

pub tor qa { n: i64 } -> i64
qa = qb(n: n + 1): _
    |> ret0(): _ -> 0

pub tor qb { n: i64 } -> i64
qb = idv(v: n): m
    |> if(m >= 30)
        | then
            |> ret0(): _ -> 0
        | else
            |> qc(n: m + 7): q -> q

pub tor qc { n: i64 } -> i64
qc = idv(v: n - 3): m
    |> if(m < 0)
        | then
            |> qa(n: 0): q -> q
        | else
            |> qb(n: m): q -> q

pa(n: 0): r |> std/io:print.ln("{{ r:d }}")
pb(n: 0): r2 |> std/io:print.ln("{{ r2:d }}")
qa(n: 0): rq |> std/io:print.ln("{{ rq:d }}")
