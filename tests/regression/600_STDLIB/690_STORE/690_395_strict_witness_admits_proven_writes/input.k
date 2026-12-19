// Strict witness checking admits a widening read and an exact literal.
// See 690_391 for the rounding refusal and 690_390 for the full report.

[strict]

import std/io
import std/store
import std/witness

std/witness:enforce { }

std/store:new(bodies, capacity: 4) { x: f32, big: f64 }

std/store:insert(bodies) { x: 1.5, big: 2.25 }

std/store:query(bodies)
! query b |> std/store:stored { b.big: b.x }

std/store:query(bodies)
! query b |> std/store:stored { b.x: 1.5 }

std/io:print.ln("done")
