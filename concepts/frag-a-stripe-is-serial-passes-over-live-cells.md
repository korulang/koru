---
type: belief
id: frag-a-stripe-is-serial-passes-over-live-cells
provenance: temporal-fused-reactions leg (docs/temporal.md row 5) —
inspected the emitted Zig for 685_012_fused_stripe_reactions and ran
the listener-changes-the-next-guard replay end-to-end; pins 685_012,
685_013, and the BROKEN pin 685_014
ts: 2026-12-30
tags: [koru, store, stripe, reactive, scheduling, temporal]
---

# A store stripe is serial whole-corpus passes over live cells; fusion lives at the write event, not the rule (belief)

Inspected, not assumed — `output_emitted.zig` for the fused replay shows
`__store_stripe_world` as six sequential `qsweep` calls in `depends_on`
topological order, each sweep a `for (0..rows)` loop of
`guard -> body` handlers reading store cells directly
(`__koru_store_world.cross[r]`, `__koru_store_ward.spent`). There is no
parallelism in the emitted schedule today; "fused" means something
narrower and exact:

- **Rules are serial passes.** Whole corpus per rule, rules in
  dependency order. A rule's writes are visible to every later pass —
  that is the whole fusion contract at rule granularity.
- **Watches splice into the write handler.** A watch body lives inside
  `__store_write_<store>_event`, so it fires synchronously at the write
  point — including writes a rule body makes mid-sweep. A declared write
  to one column can cause another write through a listener *inside the
  same stripe*, before the next rule pass evaluates.
- **Listener effects are stripe-wide, not per-row.** Because pass N
  completes for ALL rows before pass N+1 begins, a listener's write is
  visible to every row's next-guard check that stripe — not just the
  triggering row's. Two entities crossing in one stripe both see the
  aggregate listener state; per-row serial semantics would deliver
  differently. `685_012` keeps crossings on distinct ticks for exactly
  this reason; a same-stripe double crossing is the case where fused
  and serial traces diverge, and it is unpinned pending a ruling on
  which is correct.
- **The listener cannot see the watched row.** Watch arms are
  field-granular (`! alarm a` binds the written value) with no row
  binding, and transplant purity refuses self-store references. The
  honest "listener changes the next guard" shape is therefore
  cross-store: the watch writes a singleton (`ward.spent`), and the
  next rule's guard reads it ambiently — guards are the trustworthy
  ambient-read position (rule bodies' ambient reads of other stores are
  position-dependent and stamp declared defaults in `stored` RHS and
  prints).
- **Watch→effect has a live defect.** A watch arm calling a flow whose
  result no terminal consumes emits an unused `__koru_result` binding —
  backend refuses. `685_014` pins the repro BROKEN; `685_013` proves the
  same path is fine when the terminal arm consumes the result. Until
  `src/` fixes it, effect-only producers cannot be watch terminals.

Open: whether same-stripe multi-row reactions SHOULD see aggregate
listener state (current behavior, arguably the correct atomic-budget
semantics) or per-row serial order — a spec question for whoever owns
the parallel-scheduling row, not a bug to quietly pick.
