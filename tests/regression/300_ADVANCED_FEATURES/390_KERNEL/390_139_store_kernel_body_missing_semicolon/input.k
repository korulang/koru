// TEST: a store-mode kernel op body is HOST-syntax statement text, not Koru —
// statements inside nested blocks still need their `;`. This pins the
// current (weak) diagnostic: the malformed body surfaces as a Zig syntax
// error in the emitted file, not a Koru-level refusal. Strengthen to a real
// diagnostic when kernel bodies get statement validation.

import std/io
import std/store
import std/kernel

std/store:new(world, capacity: 8) { x: f64, kind: i64 }

std/store:insert(world) { x: 0.5, kind: 0 }
std/store:insert(world) { x: 1.5, kind: 1 }

std/kernel:init(world) {}
| kernel k |> std/kernel:self { if (k.kind == 1) { k.x += 10.0 } }

std/store:query(world)
! query r |> std/io:print.ln("x {{ r.x:f }}")
