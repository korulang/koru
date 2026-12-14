
[strict]

import std/io
import std/store
import std/witness

std/witness:enforce { }

std/store:new(bodies, capacity: 4) { x: f32, big: f64 }

std/store:insert(bodies) { x: 1.5, big: 2.25 }

std/store:query(bodies)
! query b |> std/store:stored { b.x: 0.1 }

std/io:print.ln("done")
