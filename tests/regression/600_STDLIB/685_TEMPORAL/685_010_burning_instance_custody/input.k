// PINS temporal-instance-custody (docs/temporal.md row 4, the Burning
// replay in docs/reactive-playback.md): state entry owns a local playback
// offset per entity, and removal + slot reuse never transfers an old
// activation's obligations to the replacement.
//
// The entity store carries the whole activation on the row — entry offset,
// pending completion (`due`), crossing edge state (`prev`/`cross`/`ready`) —
// so custody is structural: take() destroys the record with the row and a
// fresh insert mints zeroed fields under a new handle generation. Standing
// rules evaluate at each `stripe` tick in depends_on order:
//
//   activate    burning 0->1 stamps entry/tick, arms due = tick + 50
//   deactivate  burning ->0 cancels the pending completion exactly once
//   cross-set   prev < 70 <= damage sets ready + cross (action one)
//   cross-check requires cross AND ready, logs the crossing, settles (two)
//   heal        damage back under 70 clears ready (spec: clear on healing)
//   prev-rise/fall keep the edge sample current after the crossing rules
//   burnout     due <= tick completes the activation's obligation once
//
// The replay is docs/reactive-playback.md's table verbatim: A crosses at
// local 10 and again at local 30 after a heal (the "two crossings" of the
// 60,75,80,65,70,70 replay), B enters at shared 30 with its own offset and
// crosses at local 10, A is taken at 41 and C reuses the slot — A's due=50
// completion is due exactly at t50 and must NOT fire, C crosses at local
// 10 on its own schedule, B and C burn out at their own entry+50, and a
// restart of B cancels once and re-arms at entry=100.
//
// Guard log must read A, A, B, C — the cross lines below pin it.

import std/io
import std/store

std/store:new(world, capacity: 4) {
    id: i64, burning: i64, active: i64, entry: i64, due: i64,
    tick: i64, damage: f64, prev: f64, ready: i64, cross: i64
}
std/store:new(ctl, capacity: 1) { ha: 0[i64], hb: 0[i64], hc: 0[i64] }

[name(activate)]std/store:rule(world)
! row { [row]e, [id]h } when e.burning == 1 and e.active == 0
    |> std/store:stored { e.active: 1, e.entry: e.tick, e.due: e.tick + 50, e.prev: e.damage, e.ready: 0, e.cross: 0 }
    |> std/io:print.ln("activate {{ e.id:d }} entry={{ e.tick:d }}")

[name(deactivate)]std/store:rule(world)
! row { [row]e, [id]h } when e.burning == 0 and e.active == 1
    |> std/store:stored { e.active: 0, e.due: 0, e.ready: 0, e.cross: 0 }
    |> std/io:print.ln("cancel {{ e.id:d }}")

[name(cross-set)|depends_on(activate, deactivate)]std/store:rule(world)
! row { [row]e, [id]h } when e.active == 1 and e.prev < 70.0 and e.damage >= 70.0
    |> std/store:stored { e.ready: 1, e.cross: 1 }

[name(cross-check)|depends_on(cross-set)]std/store:rule(world)
! row { [row]e, [id]h } when e.cross == 1 and e.ready == 1
    |> std/io:print.ln("cross {{ e.id:d }} local={{ e.tick - e.entry:d }}")
    |> std/store:stored { e.cross: 0 }

[name(heal)|depends_on(cross-set, cross-check)]std/store:rule(world)
! row { [row]e, [id]h } when e.active == 1 and e.prev >= 70.0 and e.damage < 70.0
    |> std/store:stored { e.ready: 0 }
    |> std/io:print.ln("heal {{ e.id:d }}")

[name(prev-rise)|depends_on(cross-set, cross-check, heal)]std/store:rule(world)
! row { [row]e, [id]h } when e.active == 1 and e.prev < e.damage
    |> std/store:stored { e.prev: e.damage }

[name(prev-fall)|depends_on(cross-set, cross-check, heal)]std/store:rule(world)
! row { [row]e, [id]h } when e.active == 1 and e.prev > e.damage
    |> std/store:stored { e.prev: e.damage }

[name(burnout)|depends_on(activate)]std/store:rule(world)
! row { [row]e, [id]h } when e.active == 1 and e.due != 0 and e.due <= e.tick
    |> std/io:print.ln("burnout {{ e.id:d }} local={{ e.tick - e.entry:d }}")
    |> std/store:stored { e.due: 0 }

// t0: A enters Burning
std/store:insert(world) { id: 1, burning: 0, active: 0, entry: 0, due: 0, tick: 0, damage: 60.0, prev: 60.0, ready: 0, cross: 0 }
| row h |> std/store:stored { ctl.ha: h }
std/store:stored { world[ctl.ha].burning: 1, world[ctl.ha].tick: 0 }
std/io:print.ln("-- t0")
std/store:stripe(world)

// t10: A damage 75 -> first crossing
std/store:stored { world[ctl.ha].tick: 10, world[ctl.ha].damage: 75.0 }
std/io:print.ln("-- t10")
std/store:stripe(world)

// t20: A damage 80 -> no repeat
std/store:stored { world[ctl.ha].tick: 20, world[ctl.ha].damage: 80.0 }
std/io:print.ln("-- t20")
std/store:stripe(world)

// t25: heal A to 65 -> ready clears
std/store:stored { world[ctl.ha].tick: 25, world[ctl.ha].damage: 65.0 }
std/io:print.ln("-- t25")
std/store:stripe(world)

// t30: A damage 70 -> second crossing; B enters Burning on its own offset
std/store:stored { world[ctl.ha].tick: 30, world[ctl.ha].damage: 70.0 }
std/store:insert(world) { id: 2, burning: 0, active: 0, entry: 0, due: 0, tick: 30, damage: 60.0, prev: 60.0, ready: 0, cross: 0 }
| row h |> std/store:stored { ctl.hb: h }
std/store:stored { world[ctl.hb].burning: 1 }
std/io:print.ln("-- t30")
std/store:stripe(world)

// t40: A holds 70 (no repeat); B damage 75 -> B crosses at local 10
std/store:stored { world[ctl.ha].tick: 40, world[ctl.ha].damage: 70.0 }
std/store:stored { world[ctl.hb].tick: 40, world[ctl.hb].damage: 75.0 }
std/io:print.ln("-- t40")
std/store:stripe(world)

// t41: take A, insert C into the freed slot, C enters Burning
std/store:take(world[ctl.ha])
| item gone |> std/io:print.ln("take {{ gone.id:d }}")
std/store:insert(world) { id: 3, burning: 0, active: 0, entry: 0, due: 0, tick: 41, damage: 60.0, prev: 60.0, ready: 0, cross: 0 }
| row h |> std/store:stored { ctl.hc: h }
std/store:stored { world[ctl.hb].tick: 41 }
std/store:stored { world[ctl.hc].burning: 1 }
std/io:print.ln("-- t41")
std/store:stripe(world)

// t50: B damage 80, C damage 60 at local 9; A's due=50 is due NOW and suppressed
std/store:stored { world[ctl.hb].tick: 50, world[ctl.hb].damage: 80.0 }
std/store:stored { world[ctl.hc].tick: 50, world[ctl.hc].damage: 60.0 }
std/io:print.ln("-- t50")
std/store:stripe(world)

// t51: C damage 75 -> C crosses at local 10
std/store:stored { world[ctl.hc].tick: 51, world[ctl.hc].damage: 75.0 }
std/io:print.ln("-- t51")
std/store:stripe(world)

// t80: B reaches its own due (entry 30 + 50)
std/store:stored { world[ctl.hb].tick: 80 }
std/store:stored { world[ctl.hc].tick: 80 }
std/io:print.ln("-- t80")
std/store:stripe(world)

// t91: C reaches its own due (entry 41 + 50)
std/store:stored { world[ctl.hb].tick: 91 }
std/store:stored { world[ctl.hc].tick: 91 }
std/io:print.ln("-- t91")
std/store:stripe(world)

// restart: B stops Burning (cancels its obligation once), then re-enters
std/store:stored { world[ctl.hb].burning: 0, world[ctl.hb].tick: 95 }
std/io:print.ln("-- t95")
std/store:stripe(world)
std/store:stored { world[ctl.hb].burning: 1, world[ctl.hb].tick: 100 }
std/io:print.ln("-- t100")
std/store:stripe(world)

// t150: restarted B burns out on its NEW schedule (entry 100 + 50)
std/store:stored { world[ctl.hb].tick: 150 }
std/store:stored { world[ctl.hc].tick: 150 }
std/io:print.ln("-- t150")
std/store:stripe(world)

std/store:query(world)
! query e |> std/io:print.ln("row id={{ e.id:d }} burning={{ e.burning:d }} active={{ e.active:d }} entry={{ e.entry:d }} due={{ e.due:d }} tick={{ e.tick:d }} damage={{ e.damage:f }}")
