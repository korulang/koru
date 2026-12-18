// PINS that std/grid:stored's transform fires when a blank line separates the
// import block from the first construct — the shape a kernelwar session
// reported as silently dropping the transform (the write fell through to an
// undeclared stored_event call with no diagnostic). The write rides a `! each`
// continuation, which is the form real grid workloads use.
import std/io
import std/grid

std/grid:new(vec, size: 8) { p: 0[i64] }
for(0..8)
! each i |> std/grid:stored { vec[i].p: 7 }
| done |> std/io:print.ln("p7={{ vec[7].p:d }}")
