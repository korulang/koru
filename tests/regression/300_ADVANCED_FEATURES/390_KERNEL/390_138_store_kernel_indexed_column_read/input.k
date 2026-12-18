// TEST: std/kernel store-mode may READ an indexed column — the guard refuses
// writes only, because reads cannot stale the index. `k.kind` in the
// condition is legal; `k.x` is the only column written.

import std/io
import std/store
import std/indexes
import std/kernel

std/store:new(world, capacity: 8) { x: f64, kind: i64 }
std/indexes:store(world, kind)

std/store:insert(world) { x: 0.5, kind: 0 }
std/store:insert(world) { x: 1.5, kind: 1 }

std/kernel:init(world) {}
| kernel k |> std/kernel:self { if (k.kind == 1) { k.x += 10.0; } }

std/store:query(world)
! query r |> std/io:print.ln("x {{ r.x:f }}")
