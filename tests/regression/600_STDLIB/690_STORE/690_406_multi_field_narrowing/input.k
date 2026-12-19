// The first field widens safely. The second field must still be checked.
import std/io
import std/store

std/store:new(bodies, capacity: 4) { x: f32, big: f64 }

std/store:insert(bodies) { x: 1.5, big: 2.25 }

std/store:query(bodies)
! query b |> std/store:stored { b.big: b.x, b.x: b.x + b.big }

std/store:query(bodies)
! query r |> std/io:print.ln("x {{ r.x:f }}")
