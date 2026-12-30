---
type: belief
id: frag-an-activation-is-its-entity-row
provenance: temporal-instance-custody leg (docs/temporal.md row 4,
todo.temporal.kz) — the Burning replay in docs/reactive-playback.md ran
end-to-end on row-local activation state with zero new stdlib surface;
pins 685_010 + 685_011
ts: 2026-12-28
tags: [koru, store, temporal, custody, obligations, hsm]
---

# An activation is its entity row — lifetime, offset, and obligations are fields, not objects (belief)

The temporal custody question — "can state entry own a local playback offset
while an overlapping spawn issues an independent obligation?" — resolves
without any playback object at all. Put the whole activation on the entity
row: `entry` (the local offset's anchor), `due` (the pending completion in
shared ticks), `prev`/`cross`/`ready` (the crossing edge state). Then every
custody property the spec demands falls out of machinery that already
exists:

- **Interleaved spawns are free.** Each row stamps its own `entry` at
  activation; `local = tick - entry` is per-row arithmetic, never a shared
  clock. B entered at shared 30 while A was mid-burn and crossed at local
  10 — the same local instant A crossed at shared 10 — with no coordination.
- **Removal is the cancel.** `take()` destroys the record with the row.
  A's `due=50` was pending when A was taken at 41; at shared 50 the
  burnout rule found no row and the completion never fired. Cancellation
  needs no bookkeeping because there is nothing left to cancel.
- **Slot reuse cannot inherit.** The replacement inserts with zeroed
  fields and a fresh handle generation. The parked stale handle traps on
  any write (685_011) — a dead activation's completion can never be
  delivered to the entity now holding the slot.
- **Restart is deactivate + activate.** `burning` 1→0 runs the cancel
  rule once (guard requires `active==1`, so it cannot repeat); 0→1
  re-stamps `entry`/`due`. The old obligation is gone before the new one
  exists — no transfer window.

This evicts the todo's fallback: "a mandatory allocated playback object for
each activation **if** lifetime follows the state or row." Lifetime DOES
follow the row, so the object is not merely unnecessary — it would be a
second source of truth that can disagree with the row's death.

Two composition rules the replay surfaced:

- **Rules are the per-tick evaluator; watches are the per-write one.**
  `std/store:rule` arms evaluate at `stripe` (and once at row birth), in
  `depends_on` whole-pass order — that is where activate/cross/burnout
  live. Field watches fire synchronously per write. An activation driven
  by a shared-ms replay ticks once per step: writes land, one stripe
  evaluates every row. Ambient reads of *other* stores inside rule bodies
  are live in every position — guard, `stored` RHS, and print all emit
  the cell. (Corrected: an earlier version claimed they stamped the
  declared default; the `0` was a birth-fire reading the cell's true
  pre-write value, not a lowering defect.) The shared tick must still
  ride on the row (`e.tick`): a cross-store read makes correctness depend
  on program-order write timing, and row-local state removes the
  dependence entirely.
- **Edge state needs a sync pass ordered after the detector.** A crossing
  rule that consumed `prev` itself would hide the heal: damage 80→65 must
  still update `prev` so the next 65→70 re-crosses. Split the detector
  (`cross-set` reads `prev`) from the sampler (`prev-rise`/`prev-fall`
  write `prev = damage`) with a `depends_on` edge — and note `!=` in a
  rule guard currently mis-emits (`__koru_r` shadow, backend error), so
  the two directions are two rules.

Open: resume-with-position (activation persisting across a state exit and
re-entering mid-track) is unspecified — the current shape restarts the
offset on every entry, which matches "state entry owns the offset" but
may not match a gameplay "resume".

Resolved since: fused reactions (row 5, `685_012_fused_stripe_reactions`).
A listener that changes the next guard does not need row context in the
watch — the watch writes a singleton the next rule's guard reads
ambiently, and the stripe's whole-corpus passes make the write visible
stripe-wide. The schedule that makes this honest is
`frag-a-stripe-is-serial-passes-over-live-cells`.
