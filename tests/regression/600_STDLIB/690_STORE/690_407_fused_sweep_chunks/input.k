import std/io
import std/store

std/store:new(total) { n: 0[i64] }
std/store:new(rows, capacity: 524289) { x: i64, y: i64 }
std/store:new(seen, capacity: 524289) { x: i64 }
std/store:watch(seen)
! x value |> std/io:print.ln("seen {{ value:d }}")

tor bump {}
bump = std/store:query(rows)
! query r |> std/store:stored { r.x: r.x + 1 }

tor twice {}
twice = std/store:query(rows)
! query r |> std/store:stored { r.y: r.x * 2 }

tor observe {}
observe = std/store:query(seen)
! query s |> std/store:stored { s.x: s.x + 1 }

tor tick {}
tick = observe() |> bump() |> twice() |> observe()

std/store:insert(seen) { x: 4 }
std/store:insert(seen) { x: 8 }
for(0..524289)
! each i |> std/store:insert(rows) { x: @as(i64, @intCast(i)), y: 0 }
tick()
std/store:query(rows)
! query r |> std/store:stored { total.n: total.n + r.y }
std/io:print.ln("{{ total.n:d }}")
