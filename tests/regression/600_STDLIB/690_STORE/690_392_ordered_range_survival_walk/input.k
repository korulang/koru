// Coverage witness: an ordered-index range query whose body writes the
// indexed column outside the range, forcing the survival walk and finishing.
import std/store
import std/indexes
import std/io

std/store:new(players, capacity: 8) { key: i64, val: i64 }
std/indexes:ordered(players, key)

std/store:insert(players) { key: 1, val: 10 }
std/store:insert(players) { key: 2, val: 20 }

std/store:query(players)
! query p when p.key >= 2 |> std/store:stored { p.key: 0 } |> std/io:print.ln("moved {{ p.val:d }}")

std/io:print.ln("done")
