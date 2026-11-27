// TEST: std/kernel store-mode refuses writes to indexed columns. Kernel ops
// write raw SoA columns and bypass std/indexes maintenance, so an indexed
// column written behind the index's back goes silently stale — the guard
// refuses at compile time. Reads of indexed columns stay legal.

import std/store
import std/indexes
import std/kernel

std/store:new(world, capacity: 8) { x: f64, kind: i64 }
std/indexes:store(world, kind)

std/store:insert(world) { x: 0.0, kind: 0 }
std/store:insert(world) { x: 1.0, kind: 1 }

std/kernel:init(world) {}
| kernel k |> std/kernel:self { k.kind += 1 }
