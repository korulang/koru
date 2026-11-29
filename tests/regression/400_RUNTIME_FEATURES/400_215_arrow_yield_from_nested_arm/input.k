// PIN (aspirational, red): `-> expr` yield from a NESTED branch arm inside
// a `= chain` impl of a `-> T` tor. `call: bind -> expr` yields at chain
// top level (320_146 via=rem2), and `| then -> a` yields inside if-arms —
// but a `->` on a regular `| branch` arm nested in the chain is refused
// (KORU010 "not a continuation") and there is no spelling that lets a
// deep arm produce the enclosing tor's return. Surfaced by
// beji-dispatcher's poll-pass (every terminal arm must yield i32).

pub tor pick { x: i64 }
| yes i64
| no

pub tor deep { x: i64 } -> i64

deep =
    pick(x: x)
    | yes v -> v
    | no -> 0

deep(x: 1): r |> _
