// At 2^24 the first +1 rounds away in f32. A double accumulator prints 2.
import std/io
import std/store

std/store:new(ents, capacity: 8) { x: f32 }
std/store:new(check) { sum: 0.0[f32] }
std/store:new(out) { v: 0.0[f32] }

std/store:watch(out)
! v x |> std/io:print.ln("checksum {{ x:f }}")

std/store:insert(ents) { x: 16777216.0 }
std/store:insert(ents) { x: 1.0 }
std/store:insert(ents) { x: -16777216.0 }
std/store:insert(ents) { x: 1.0 }

std/store:query(ents)
! query e |> std/store:stored { check.sum: check.sum + e.x }

std/store:stored { out.v: check.sum }
