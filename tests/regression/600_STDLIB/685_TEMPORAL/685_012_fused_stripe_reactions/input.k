// PINS temporal-fused-reactions (docs/temporal.md row 5): the crossing
// behavior compiled into a store stripe, with a listener whose write
// changes the next guard's outcome inside the same stripe.
//
// Shape: a plural `world` store carries per-entity crossing state
// (prev/cross/ready/alarm). A field watch on `alarm` is the listener —
// every alarm write a rule declares spends one unit of the singleton
// `ward` budget, synchronously at the write site. The deliver/hold
// guards then read `ward.spent` ambiently, so the listener's fused
// write decides which guard fires. Emitted schedule (inspected):
// `__store_stripe_world` runs six whole-corpus rule sweeps in depends_on
// order; each sweep is `for row in rows { guard -> body }`, and watch
// bodies are spliced inside `__store_write_world_event` — serial rule
// passes, synchronous write-point listeners, no parallelism.
//
// Replay: A crosses twice (delivered — ward budget 2), heals between
// crossings, then B crosses once the budget is spent (held). ward.spent
// ends at 3 against budget 2.

import std/io
import std/store

std/store:new(world, capacity: 4) { id: i64, damage: f64, prev: f64, alarm: i64, cross: i64, ready: i64 }
std/store:new(ctl, capacity: 1) { ha: 0[i64], hb: 0[i64] }
std/store:new(ward) { spent: 0[i64], budget: 2[i64] }

// the listener: every alarm write spends one ward delivery, fused at the write
std/store:watch(world)
! alarm a |> std/store:stored { ward.spent: ward.spent + 1 }
    |> std/io:print.ln("ward-spent")

[name(cross-set)]std/store:rule(world)
! row { [row]e, [id]h } when e.prev < 70.0 and e.damage >= 70.0
    |> std/store:stored { e.ready: 1, e.alarm: 1, e.cross: 1 }

[name(cross-deliver)|depends_on(cross-set)]std/store:rule(world)
! row { [row]e, [id]h } when e.cross == 1 and e.ready == 1 and ward.spent <= ward.budget
    |> std/io:print.ln("cross {{ e.id:d }}")
    |> std/store:stored { e.cross: 0 }

[name(cross-hold)|depends_on(cross-set)]std/store:rule(world)
! row { [row]e, [id]h } when e.cross == 1 and ward.spent > ward.budget
    |> std/io:print.ln("hold {{ e.id:d }}")
    |> std/store:stored { e.cross: 0 }

[name(heal)|depends_on(cross-set, cross-deliver, cross-hold)]std/store:rule(world)
! row { [row]e, [id]h } when e.prev >= 70.0 and e.damage < 70.0
    |> std/store:stored { e.ready: 0 }
    |> std/io:print.ln("heal {{ e.id:d }}")

[name(prev-rise)|depends_on(cross-set, cross-deliver, cross-hold, heal)]std/store:rule(world)
! row { [row]e, [id]h } when e.prev < e.damage
    |> std/store:stored { e.prev: e.damage }

[name(prev-fall)|depends_on(cross-set, cross-deliver, cross-hold, heal)]std/store:rule(world)
! row { [row]e, [id]h } when e.prev > e.damage
    |> std/store:stored { e.prev: e.damage }

// t0: A and B enter at damage 60
std/store:insert(world) { id: 1, damage: 60.0, prev: 60.0, alarm: 0, cross: 0, ready: 0 }
| row h |> std/store:stored { ctl.ha: h }
std/store:insert(world) { id: 2, damage: 60.0, prev: 60.0, alarm: 0, cross: 0, ready: 0 }
| row h |> std/store:stored { ctl.hb: h }
std/io:print.ln("-- t0")
std/store:stripe(world)

// t10: A damage 75 -> crossing 1 (ward delivers: spent 1 <= 2)
std/store:stored { world[ctl.ha].damage: 75.0 }
std/io:print.ln("-- t10")
std/store:stripe(world)

// t20: A damage 80 -> no repeat
std/store:stored { world[ctl.ha].damage: 80.0 }
std/io:print.ln("-- t20")
std/store:stripe(world)

// t25: heal A to 65
std/store:stored { world[ctl.ha].damage: 65.0 }
std/io:print.ln("-- t25")
std/store:stripe(world)

// t30: A damage 70 -> crossing 2 (ward delivers: spent 2 <= 2)
std/store:stored { world[ctl.ha].damage: 70.0 }
std/io:print.ln("-- t30")
std/store:stripe(world)

// t40: B damage 75 -> crossing 3 (ward spent: spent 3 > 2 -> hold)
std/store:stored { world[ctl.hb].damage: 75.0 }
std/io:print.ln("-- t40")
std/store:stripe(world)

// t50: A and B damage 80 -> no further crossings
std/store:stored { world[ctl.ha].damage: 80.0 }
std/store:stored { world[ctl.hb].damage: 80.0 }
std/io:print.ln("-- t50")
std/store:stripe(world)

std/io:print.ln("ward spent={{ ward.spent:d }} budget={{ ward.budget:d }}")
