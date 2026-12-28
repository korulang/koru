# std/hsm — value analysis

**Status:** discussion document. This argues the case back and forth and lands
on a decision procedure, not a verdict. Nothing here is implemented; every
Koru-side claim is **unmeasured** until compiled (repo doctrine).

**Date:** 2026-12-18
**Origin:** `docs/handoff-edo.md` (untracked) + design session 2026-12-18
**Name:** `std/hsm` — settled this session. `edo` was a mythology placeholder
born of not yet knowing what the thing was; HSM (hierarchical state machine)
is the concept's real name and the term agents and humans already search for.

---

## 1. The question

The handoff asks: *can an author draw two concurrent sequences, give their
enclosing phase a way to interrupt both, and see the exact decision the
running program made — and what is the smallest ordinary Koru library that
answers this?*

This document asks the prior question the handoff left open: **is a library
the right answer at all, and if so, in what form?** The Godot reference
(`armored-rail`) proves the *semantics* are real and subtle. It does not
prove Koru needs a runtime evaluator — and assuming it does would import
Godot's workaround for a problem Koru's substrate may not have.

The deliverable this document is for: a decision, argued honestly, about
whether `std/hsm` earns stdlib admission — and if so, which of three
candidate forms it takes.

---

## 2. Prior art — the four points that bracket the space

| Prior art | Form | Fate | What it teaches |
|---|---|---|---|
| **Libero (1991, iMatix/Hintjens)** | FSM as declarative *dialog* table → **code generation** | The ancestor — Koru's claimed lineage | State machines as legible spec, compiled away; zero runtime engine |
| **WF (.NET, ~2006)** | FSM as *platform*: XAML designer + rules engine + persistence + tracking | Corpse — platform ambition | The failure mode: third-format serialization drift, persistence/versioning hell, abstraction cost > payoff |
| **XState (JS/TS)** | FSM as *runtime library* over declarative config | Thriving — library discipline | The vocabulary works: hierarchy, `parallel` states, guards, actions, inspectable snapshot |
| **Godot EDO (armored-rail)** | FSM as *polling evaluator* over resource-data graphs | Working; semantics being mined | The contract: concurrent tracks, predicate completion, ordered guards, settlement, trace |
| **Harel statecharts (1987)** | The conceptual ancestor | Canonical | Hierarchy + orthogonality (concurrent regions) — what "HSM" names |

Conceptual neighbors worth naming so the choice is deliberate: **SCXML**
(W3C standard serialization of statecharts — interop reference, not a
candidate syntax) and **behavior trees** (the other canonical answer to
"agent/sequence over time" — wins for task execution, loses for declarative
narrative state; the doc should say why).

**The bracket:** Libero proves compiled-spec works; XState proves
library-form works; WF proves platform-form dies. Koru's lineage argues for
the Libero end; the trace/inspection requirement argues the runtime state
must exist somewhere. The question is where.

---

## 3. The semantics being ported — demonstrated facts

Verified against source this session, not from the handoff's prose.
Reference: `../armored-rail/scripts/edo/edo_controller.gd` (1043 lines),
`edo_graph.gd`, `edo_state_node.gd`, `scripts/missions/first_contact.gd`,
`tests/test_first_contact.gd`, `tests/test_edo_tracks.gd`,
`scripts/autoloads/edo_state.gd`, `scripts/expression_evaluator.gd`.

The Godot resolver's correctness lives in six commitments that are invisible
in any prose description:

1. **Polling, not reactive.** Every leaf under every live cursor has its
   `completion_expr` evaluated *every frame*. Enter fires on first sight
   under the cursor; a leaf already satisfied at activation completes
   synchronously — no frame lag.

2. **Cursor algebra.** `active_node_id` = primary cursor;
   `track_cursors` = per-track cursors keyed by track *root* id.
   `_track_ids()` snapshots track cursors (dict insertion order) then the
   primary cursor **last** — children settle before the parent reads them.

3. **Five-step per-cursor sequence, in order:** open nested tracks →
   active-leaf completion → leaf-descendant completion → parent completion
   (all-gating-children *or* explicit expr; explicit-expr + incomplete
   children → **descend** to first incomplete child) → transitions
   (first true guard in authored order).

4. **Node-complete ≠ track-complete.** A track root's `is_completed` flips
   on its own expression — that drives descent to the next beat — but the
   enclosing phase only counts it *landed* when `track_cursors` no longer
   holds the root (`_all_children_complete`, ~L878). **This is the whole
   point of the strengthened probe.**

5. **The transition quirk.** `_transition_to` deactivates
   `active_node_id` — the *primary* cursor — regardless of which track's
   guard fired. First Contact routes *around* it for hold→escort (uses
   descent) but *relies* on it for escort→delivered (deactivating siege IS
   the win). **Open ruling:** preserve as semantics, or rule it a Godot bug
   and fix in the Koru spec?

6. **Settlement is synchronous within one tick.** Outcome `on_enter` sets
   `mission_settled` → its own completion expr is immediately true →
   immediate-completion → deactivate → root expr → done. Tests assert
   single-frame settle.

Also demonstrated:

- **Facts live outside the graph.** `EDOState` = global mutable
  counters/flags/timers with `c_*`/`f_*`/`t_*` namespaces and standard
  counters seeded on `reset()`. Guards/actions are *string expressions*
  interpreted per-frame by `ExpressionEvaluator` with helper functions
  (`SET`, `INCREMENT`, `START_TIMER`, `TIME`, `EVAL_LEVEL`, `TRIGGER_COMMS`,
  `DAMAGE_CHARACTER`, …). **This is a second evaluator — the exact
  fragmentation the stdlib admission discussion warns about.**
- **Vestigial/dead fields:** `failure_expr`/`fatal` unread (loss = transition
  to graded outcome), `implicit` nodes always-evaluated,
  `gates_completion=false` for beside-the-objectives branches,
  `progress_*`/`editor_*`/`sixdigit_*` = HUD/editor metadata.
- **The probe** (from challenge session `01a28947`, verified against real
  Godot): raise `behemoth_close` before hold expiry → both track roots
  complete while cursors live → `OVERLAP siege {upon_us:upon_her,
  hold:escort} true true false` → `harvester_lost` settles in one tick at
  grade 0.4, cursors empty. The older test leaves pursuit on `upon_us`, so
  a resolver that mistakes completed track *roots* for finished *tracks*
  passes it — the probe exists to catch exactly that.

---

## 4. What Koru already has — demonstrated facts

**`std/store` is the state transition engine.** Its own header
(`koru_std/store.kz:1-4`): *"Reactive Stores — Application state as a
compiled-reactivity substrate."* Concretely:

- typed state, comptime-named, sole write path (`stored`), phantom
  obligations on handles
- guarded transitions: `rule ... when guard |> body`; watches/interceptors
  **transplanted into the write path at compile time** — no runtime registry
- **atomic cascades**: *"write + full cascade is the atomicity unit"* —
  interceptors sequenced first, watches observe settled state
- derived reads via `query`/`stripe` chains

War Train (`~/src/ogun/wartrain/main.k`, 3908 lines) is the existence
proof: progression (`line.story`), boss raid lifecycle (`raid.active`),
wave clock, north boundary (`outside`, L948), radio cues — all running as
`when`-guarded rules over stores today, zero graph machinery.

**The naming insight (this session's finding):** "store" names the
container; the thing is a reactive state-transition substrate. Every
future session will hit the same cognitive block the handoff's author did —
the handoff treats store as an ingredient while still designing a polling
resolver. Belongs in the garden as a fragment regardless of what else
ships.

**Other substrate:**

- **Flows/continuations** — actions and sequencing; trees, no re-entry or
  memory (can't express "return to earlier state")
- **Phantom types** (`<list!>`, `*T<state>`) — compile-time lifecycle
  proofs; wrong niche for runtime-data-driven transitions
- **Trellis** (`koru_std/trellis.kz`) — comptime AST-shape laws:
  `define`/`enforce`/`check`, regex over serialized ancestry paths,
  dissolves at Stage C, KORU165 located refusals. The precedent for
  "declaration as comptime data + comptime law."
- **Pump** — participant composition (`step`/`live`/`wait` verbs)
- **ccp** (`koru_std/ccp.kz`) — runtime transition taps → JSONL, `--ccp`
  gated; the existing observability seam
- **explain** (`koru_std/explain.kz`) — comptime AST explainers per library
- **list.kz/list.push.kz** — library-owned handle/operation patterns
  (borrowed-handle precedent from the challenge session)

**Measured walls (from `store.kz` header + pins):**

- Multiple watches on one field: **STILL WALLED** — ordered guards can't be
  N watches; they'd be one rule body with if/else, or need a ruling
- Self-write doesn't re-enter (pin `690_232`); cross-store cascades work
  (`690_259`) — whether EDO settlement needs same-store re-entry is
  **encoding-dependent, unmeasured**
- No graph/hierarchy/track vocabulary, no trace-join to semantic IDs
- Whether store cascades can express *synchronous settlement* (Godot's
  one-tick settle) **is unmeasured** — atomicity unit suggests yes
  cross-store; same-store loops are severed

**Nothing named statechart/HSM/EDOGraph exists** in `koru_std/`,
`tests/`, `docs/`, `concepts/` — verified by search this session.

---

## 5. The argument, both sides

### The case for `std/hsm`

1. **The problem class is proven and recurring.** Hand-rolled narrative /
   workflow state machines are the most commonly broken subsystem in
   software. Armored Rail's history is the receipt: a live loss-guard bug
   (she died mid-escort, mission ran forever), the transition-kills-primary
   quirk found in play, a stale early-entry workaround, vestigial
   `failure_expr` nobody reads. Every game that hand-rolls this in flags
   reinvents the same bug class.

2. **The stdlib is a teaching surface and an agent prior** (Lars's
   doctrine, this session): it encodes not what you *can* do but what you
   *should* reach for. `std/signal:pole` is five lines of arithmetic —
   it's in the stdlib because it teaches "reach for a leaky integrator."
   Without `std/hsm`, every agent session hand-rolls flag-soup
   (`line.story`, `raid.active`, scattered `when` guards) because that's
   the shape the substrate suggests. The library inoculates against a
   class of semantic error by making the correct structure the path of
   least resistance.

3. **The artifact is the product.** "Draw two concurrent sequences, give
   the phase a way to interrupt both, and *see the exact decision*" — a
   pile of `when` rules can't answer "why is siege still open?" as a
   queryable fact joined to stable node IDs. The graph-as-legible-data
   feeds the trace, the (future) editor, and the teaching surface at once.

4. **Lineage.** Koru claims descent from Libero — whose entire thesis was
   that the state machine should be a *readable declarative table*,
   compiled, not interpreted. `std/hsm` is the HSM generalization of that
   dialog. The blog post (`korulang_org`: "Standing on Shoulders") already
   documents the debt; this would be the debt made structural.

5. **The name is discoverable.** `hsm` is vocabulary agents and humans
   already have (Harel, SCXML, XState docs). `edo` was unfindable
   mythology — a name only insiders could decode.

### The case against (steelman, strongest form)

1. **The substrate may already be the answer.** Store rules ARE a state
   transition system. Guards = `when`, transitions = rule bodies writing
   `stored`, "concurrent tracks" = independent rules (no cursor contention
   — rules don't need cursors), hierarchy = derived booleans. The cursor
   bugs the handoff catalogs are bugs *of the cursor model* — a model
   Koru doesn't need. You could encode the siege shape as store rules
   today; the question is only whether it's *legible*.

2. **It currently deletes nothing.** The trellis admission bar: name a
   shape nothing could say, delete hand-rolled code, fork no mechanism,
   cost nothing. `std/hsm` today: War Train's districts don't exist (no
   spaghetti to collapse), Armored Rail's controller is GDScript, one
   committed consumer is a proposal in a handoff. **Below the bar as it
   stands.**

3. **WF is the ghost.** Platform ambition killed it: designer-coupled
   serialization, persistence/versioning for long-running processes,
   abstraction cost > payoff. Any drift toward serialized graph formats,
   run persistence, or general-workflow scope is the same death.

4. **A runtime tick library is a second evaluator in disguise.** If
   guards become re-interpreted strings (the Godot design), we've built
   `ExpressionEvaluator` twice — the exact fragmentation feared. The only
   safe forms are: compiled predicate refs (koruc is the evaluator) or
   comptime lowering (the machine dissolves into the substrate).

5. **"Teaching surface" can canonize the wrong approach.** If the probe
   shows position should be *derived* rather than cursor-stored, then
   teaching the Godot-shaped tick resolver teaches a workaround. A library
   that teaches wrong is worse than none.

### Where it lands

The honest synthesis: **"we need a state transition engine" is dead as a
justification — the engine exists and is compiled.** What survives is
narrower: *we may need a graph vocabulary over it* — named states,
hierarchy, concurrent regions, ordered guards, legible whole-machine
structure, and the trace join — **in the smallest form that survives the
probe.** The function-chain position (raw store rules) is the null
hypothesis to beat, not a strawman; the probe exists to measure exactly
where raw rules stop being enough.

---

## 6. Candidate forms

Three forms, honestly costed. The probe picks; nothing here commits.

### Form A — pattern over stores (zero new library)

Document the encoding: states as store fields, transitions as rules,
completion as derived queries. Cost: cheapest. Risk: the machine stays
smeared — no whole-machine legibility, no trace join, every game
re-derives gating/track-completion semantics. This is the null
hypothesis; probably insufficient alone, but it's the baseline the probe
must beat to justify anything more.

### Form B — thin tick library (`tick(graph, facts, clock) → effects`)

A pure function encapsulating the semantics; graph as data built by Koru
code; facts as caller-owned stores; effects returned as data; inspectable
state = the trace. Cost: small, deterministic, replayable — fits Koru's
explicit style and differential testing. Role even if Form C wins: **the
executable spec** — the reference semantics any lowering is
differentially tested against, and the only form that works with
runtime-loaded graphs. Risk: if it grows its own facts/effects systems it
becomes a second engine — keep it a pure function over caller state.

### Form C — compile-time lowering (the Libero form)

Graph declared as comptime data → trellis-style comptime law validates
well-formedness → lowering generates store rules/flows. **Cursors
dissolve**: "where is track T" becomes a query (first incomplete node in
T's chain) over completion flags — the cursor-bug class becomes
*unrepresentable*. Cost: biggest design risk — whether the lowering
preserves EDO's semantics *exactly* (ordered guards across stores,
synchronous settlement, the descend rule) is unmeasured; a lowering that
just relocates cursor algebra into generated code has hidden complexity,
not eliminated it. Benefit: zero runtime engine, the purest expression
of Koru's lineage, and the editor question transforms — the editor edits
source, never a third format.

### The guard-representation fork (decides regardless of form)

- **Guards as strings** re-interpreted at runtime = second evaluator.
  **Rejected** — this is the fragmentation the whole discussion warns
  about.
- **Guards as compiled refs** — the graph stores names of predicate tors;
  "evaluating" is calling a function; koruc is the evaluator. Bonus: an
  editor's guard palette is *computed from what compiled* — SCENE.md's
  "palette is computed from the type system" — which is the no-compromise
  answer to Godot's string-expression design.

---

## 7. The architecture sketch (proposal, not committed)

The shape that fell out of the session — consistent across forms:

```
 declaration          comptime law              lowering              runtime
 ───────────          ────────────              ────────              ───────
 HSM table as    →    trellis-style        →    store rules /      →   state lives
 comptime data        well-formedness           flows, or tick          in stores;
 (the dialog,         (reachable states,        function over            watches/ccp
  generalized         guards resolve,           caller state             see every
  to hierarchy +      regions sound,                                     transition;
  orthogonal          terminals declared)                                trace = the
  regions)                                                                  product
```

Properties this buys regardless of lowering target:

- **Declaration is data the compiler sees** — diffable, auditable, the
  legibility property that makes Libero's dialog the ancestor.
- **Well-formedness is a comptime law** — loud, located, Stage C (trellis
  precedent; KORU165-class refusals).
- **State lives in stores** — inspectable, watchable, traceable for free;
  the "see the exact decision" requirement becomes a query, not a feature.
- **Session-scoped runs** — no persistence, no versioning machinery; game
  saves own durability (serialize cursors/counters as save state — the
  game already owns that layer).

---

## 8. The WF autopsy — what `std/hsm` must never become

WF died as a platform. The failure modes map to writable constraints:

| WF killer | The constraint that avoids it |
|---|---|
| XAML third-format drift (designer ≠ code ≠ data) | Graph is Koru source or comptime data. Any editor edits `.kz` text — parse→print→parse round-trips (SCENE.md's AST-is-the-program bed). **Never a serialized middle format.** |
| Persistence/versioning hell (in-flight workflows couldn't survive deploys) | Runs are **session-scoped** — playthroughs, not business processes. No persistence service, no migration machinery, ever. |
| Platform surface (rules engine, tracking service, scheduler, bookmarks) | Guards are compiled predicate refs — koruc is the evaluator. Trace is *inspectable state*, not a tracking service; the consumer formats it. `tick` is a pure function — no ambient engine. |
| Abstraction cost > payoff (learn activities/bookmarks/persistence to do what a table did) | **Scope discipline**: `std/hsm` is NOT the way to write a linear sequence — flows and store rules already win there, and the library should say so. It exists for the one shape painful by hand: concurrent regions + interruption + graded settlement + legibility. |

**Tripwires to watch:** the editor port (defer indefinitely; if it comes,
it emits source) and any drift toward serialized graph formats or run
persistence. Everything else in this document is already on the safe side.

---

## 9. The probe as decider

Nothing about `koru_std` admission should be decided before the probe —
and the probe doesn't need stdlib membership to exist.

**Build (wherever probes live — regression family or example package,
NOT `koru_std/`):**

1. **The executable spec** — the tick contract as a precise document:
   the five-step sequence, cursor algebra, descend rule, settlement
   synchronicity, guard ordering. Form-agnostic: specifies *what must be
   true*, not *how it's evaluated*.
2. **The reference resolver** — smallest runnable Koru implementation
   (Form B shape is the natural starting point: pure function, graph as
   data, facts as inputs).
3. **The deliberate mismatch** — a variant that stores two completion
   bits (or treats track-root-complete as track-finished). It must pass
   the *old* First Contact test shape and **fail** the strengthened probe
   (`OVERLAP siege … true true false` → `SETTLED … 0.4`). If the mismatch
   can't be made to fail, the probe has no teeth and the spec is wrong.
4. **The substrate measurements** — compile small experiments answering:
   can store cascades express synchronous settlement? What does
   severed-self-edge do to same-store completion chains? What's the
   observable order of cross-store cascades? Does the lowering target
   (Form C) preserve guard ordering?

**What the probe decides:** whether the semantics are simple enough to
compile *into* the substrate (Form C) or need to exist *as* a small
runtime function (Form B). Either way the declaration and the laws are
the same — only the lowering target differs.

**Admission is earned, not granted:** probe passes + War Train districts
land as a real consumer → then `koru_std/hsm` is on the table. Until
then the honest status is *probe*, not *library*.

---

## 10. Open rulings for Lars

1. **Graph-as-data vs graph-as-code.** Leaning (this session): declaration
   as comptime data — the Libero form. Runtime-loaded graphs would force
   Form B; is that a real requirement or a Godot habit?
2. **The transition quirk** (primary-cursor deactivation): preserve as
   semantics, or rule it a Godot bug and specify the sane behavior in
   `std/hsm`? First Contact relies on it for the win path — fixing it
   means re-authoring that graph.
3. **Scope of semantics:** `implicit` nodes, `gates_completion=false`,
   `progress_*`/HUD fields, `sixdigit_*` editor IDs — carry, drop, or
   defer? (Recommendation: drop dead fields; defer editor/HUD.)
4. **Syntax spelling** — the dialog-generalized-to-HSM table. Requirements
   identified (states, hierarchy, orthogonal regions, ordered guards,
   actions, terminals, completion conditions); spelling is Lars's.
5. **Where the probe lives** — regression family vs example package;
   whether to commission an independent implementation (differential
   testing methodology supports it: two implementations, diff the traces).
6. **Naming** — `std/hsm` settled this session; confirm.

---

## 11. Lineage and attribution

**What we take from Libero** (per `korulang_org` "Standing on Shoulders"):
the dialog-as-legible-table — every transition explicit, the whole machine
readable at a glance; codegen-not-runtime (zero-cost, all magic at
comptime); fail loudly; model reality.

**What HSM adds** (Harel → XState/SCXML → Godot EDO): hierarchy,
orthogonal regions (concurrent tracks), predicate-driven completion,
graded settlement.

**What we deliberately refuse:** `$other`-style catch-alls (Koru already
bans them for required branches), hidden semantics, persistence, any
serialized third format, platform surface.

**The honoring mechanism:** attribution lives in the code — the
`std/hsm` file header should carry the lineage the way `store.kz` cites
its rulings and `trellis.kz` cites its pins: what was taken, what was
added, what was refused. Tribute is the file telling the truth about
where it came from — not a plaque.

**Naming story, honestly:** `edo` was a mythology placeholder born of not
yet knowing what the thing was; `hsm` is the name of what it became.
Both true at their moment.

---

## Appendix — evidence index

| Claim | Where |
|---|---|
| Resolver semantics (all six commitments) | `../armored-rail/scripts/edo/edo_controller.gd` (1043 lines) |
| Graph/node fields | `../armored-rail/scripts/edo/edo_graph.gd`, `edo_state_node.gd` |
| First Contact graph (siege/hold/upon_us) | `../armored-rail/scripts/missions/first_contact.gd` L183–301 |
| Loss-during-siege + escort regression tests | `../armored-rail/tests/test_first_contact.gd` L564–624 |
| Track-cursor tests | `../armored-rail/tests/test_edo_tracks.gd` |
| Facts store (counters/flags/timers) | `../armored-rail/scripts/autoloads/edo_state.gd` |
| String-expression evaluator | `../armored-rail/scripts/expression_evaluator.gd` |
| The probe + recommendation | challenge session `01a28947` (prose); handoff doc |
| Store = compiled-reactivity substrate | `koru_std/store.kz` header; pins `tests/regression/600_STDLIB/690_STORE/` |
| Self-write severed / foreign-cell read | `690_232_*`, `690_259_*` |
| Trellis precedent (comptime law) | `koru_std/trellis.kz`; `tests/regression/600_STDLIB/680_TRELLIS/` |
| Libero lineage | `~/src/korulang_org/src/routes/blog/standing-on-shoulders/+page.svx` |
| War Train consumer shape | `~/src/ogun/wartrain/main.k` (3908 lines) |
| The handoff | `docs/handoff-edo.md` (untracked) |

**Unmeasured disclaimer:** nothing in this document has been compiled this
session. Every Koru-side capability claim is a hypothesis until a test
proves it — that is what the probe is for.
