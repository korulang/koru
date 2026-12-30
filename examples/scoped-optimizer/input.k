// Give both paths the same unsigned decimal magnitude, then test both signs.
// Keep n <= 1317624576693539401 so the original n * 7 fits i64.
import std/io
import app/scopes

app/scopes:apply(simulate) { compose, inline }
app/scopes:apply(inspect) { inline, compose }

pub tor step { x: i64 } -> i64
step -> @rem(x * 7, 19)

pub tor twice { n: i64 } -> i64
twice = step(x: n): a |> step(x: a): b -> b

pub tor relay { n: i64 } -> i64
relay = twice(n): v -> v

pub tor simulate { n: i64 } -> i64
simulate = relay(n): v -> v

pub tor inspect { n: i64 } -> i64
inspect = relay(n): v -> v

pub tor magnitude { s: string } -> i64
magnitude = capture { n: 0[i64] }
! as a |> for(s)
    ! each ch |> captured { n: a.n * 10 + (ch - 48) }
| captured r -> r.n

std/io:read-lines()
! line l |> magnitude(s: l): n |> simulate(n): a |> inspect(n): b |> simulate(n: 0 - n): c |> inspect(n: 0 - n): d |> std/io:print.ln("{{ a:d }} {{ b:d }} {{ c:d }} {{ d:d }}")
| done _ |> _
| failed _ |> _
