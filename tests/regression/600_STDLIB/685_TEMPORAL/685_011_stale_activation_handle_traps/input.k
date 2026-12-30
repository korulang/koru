// PINS the custody floor under temporal-instance-custody: an activation
// handle parked in a sibling store outlives its row only until take()
// bumps the generation. Writing activation state (`due`) through the stale
// handle must trap naming the store — the replacement row that reused the
// freed slot can never receive the dead activation's completion.
//
// 690_115 pins the same trap for a bare row handle; this pins it for the
// handle an activation record is addressed by, parked across take+reuse —
// the exact shape a playback cursor would hold.

import std/io
import std/store

std/store:new(world, capacity: 4) { id: i64, active: i64, due: i64 }
std/store:new(ctl, capacity: 1) { ha: 0[i64], hb: 0[i64] }

std/store:insert(world) { id: 1, active: 1, due: 50 }
| row h |> std/store:stored { ctl.ha: h }

std/store:take(world[ctl.ha])
| item gone |> std/io:print.ln("took {{ gone.id:d }}")

std/store:insert(world) { id: 2, active: 1, due: 91 }
| row h |> std/store:stored { ctl.hb: h }

// A's activation is dead and its slot now belongs to the replacement.
// This write must trap, never land on id=2.
std/store:stored { world[ctl.ha].due: 0 }
