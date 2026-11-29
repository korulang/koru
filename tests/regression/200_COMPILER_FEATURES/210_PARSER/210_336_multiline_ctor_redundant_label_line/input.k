import std/io

tor f { a: i64 }
| ok { a: i64, z: i64 }
| bad i64

f => ok {
    a: a,
    z: 1
}

f(a: 4)
| ok o |> std/io:print.ln("{{ o.z:d }}")
| bad _ |> _
