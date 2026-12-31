# REPORT — vm-static-slice (arc 1, temporal stratum)

Worker commission: arbiter seat t1qh, `temporal/vm-static-slice`, worktree
`/Users/larsde/src/koru-vmstatic` off main `c4211fd9c`.

## Verdict

**GAPS.** The importer-owned static slice is implemented in
`probes/rive-temporal/router_dyn.py` and verified end-to-end on the named
fixture family: all four closed-VM fixtures emit `.kz`, compile through
`koruc` frontend+backend, build, and run without traps. A full-corpus sweep
emits **88 dynamic files OK**; the remaining dynamic-flagged files fail loud
with named diagnostics (taxonomy below). The oracle-vs-live pose replay diff
is **not yet run** — that needs a state-machine observer protocol
(`~/src/koru-rive/oracle/smprobe.cpp` is the starting point) and is the
honest next arc step, not hidden inside this one.

## What landed

- `router_dyn.py` (new, ~1800 lines): `is_dynamic()` census gate,
  `DynReader` (extends `GraphReader`), VM value-type decode → flat store
  schema, machine/edge/condition/action parse, settle-time emit.
- `router_hsm.py`: `board()` records `artboard_size` so
  `TransitionArtboardCondition` folds width/height/ratio to a compile-time
  constant.
- `census_vm.zig`: closed-vs-open VM usage census tool.

## Store/runtime shape emitted

One `std/store` table per file (`tree0`): a root row per machine-bearing
artboard (VM instance values `vm{n}`, solo columns `sd{n}`, `chg`
change counter, `kid{flat}` machine-row handles) plus one row per state
machine (state/duration/phase/finish, per-VM `bs`/`sc`/`um` change-baseline,
per-input `in`/`iu` used-marks). Public API per root:
`{board}.create/.take/.hsm.{machine}/{board}.store.{api}/{board}-solo-N`,
`-solomN`, `-pose-F`, `-in-{flat}-{input}`. Consumer `index.kz` owns
dispatch/write-back — untouched.

## Oracle semantics verified and encoded

- `TransitionConditionOp`: equal=0, notEqual=1, lte=2, gte=3, lt=4, gt=5.
- `TransitionValueConditionBase::m_OpValue` defaults to `equal` when key
  156 is absent (sound.riv exercises this).
- Bool input conditions: `(v && op==equal) || (!v && op==notEqual)`;
  ordering ops evaluate false.
- Comparand asymmetry: literal values only participate on the right;
  unboundable `TransitionPropertyViewModelComparator` → condition false.
- `TransitionArtboardCondition` (typeKey 497): artboard w/h/ratio is static
  per file → folded at parse; right-side or unsized use raises.
- **`canChangeState`**: transitions targeting the layer's current state are
  skipped. This is what stops always-true any-state edges
  (`ready == false -> idle`) from self-looping — found via a real segfault
  (infinite take→pass recursion) on `state_action_vm_sync`, fixed by
  emitting `state != target` into every edge test.
- Any-state edges are searched before the current state's own edges
  (`updateState` → `tryChangeState(anyState)` then `tryChangeState(current)`).
- VM trigger comparands are pending-gated: `pend{j}` = `vm{j} > bs and
  um == 0`; consume marks `um=1` on take = oracle's `useInLayer` /
  `viewModelValueChanged` "one fire moves a layer once". Because Koru
  calls are not expressions (KORU104), pend flags bind via per-state
  `pass{s}` wrappers into `pass{s}x` helpers.
- `m_settled`/`readsPendingChanges`/`changeBaselineFor` are perf gating in
  the oracle; the emitted machine re-searches each advance, which is
  observationally equivalent for closed VMs (any always-true edge converges
  via the `state != target` guard).

## Fixture receipts (compile → build → run)

| fixture | run output |
|---|---|
| state_action_vm_sync.riv | `idle done idle done` — entry→idle, `store.main.go` trigger → ready→done cascade (start-set writes `ready=1` making the exit edge true in the same settle, matching oracle ordering) |
| nested_vm_sync.riv | `main-idle \| wordmark` — two roots, nested machine instances |
| data_bind_solo.riv | `Timeline 1 solo=15/1 back=-1` — solo acid/member-index reads |
| collapse_data_binds.riv | `Timeline 1 pos0=-1` — collapsed data-bound solos emit and read |
| vm_listener_fire_event.riv | loud reject: `state machine listeners unsupported (input/viewmodel dispatch is consumer-side)` — by design |

Corpus sweep (`generate()` over all 608 assets): **88 dynamic files emit
OK**; errors are loud and named. Taxonomy of the rejects:

- consumer-side by design: `StateMachineListener*`/listener inputs,
  `NestedTrigger seed semantics unverified`, data-bound/stateful/paused
  nested artboards, `TransitionSelfComparator` (bind-source compare).
- open-VM structures: `view model N: multiple instances unsupported`.
- pre-existing importer gaps that fail identically on the static path:
  unsupported `Artboard`/`AnimationState`/`NestedArtboardLayout` fields,
  `transition flags 12/14`, unsupported object names, top-level
  `StateMachineLayer`/`DataBindContext` ordering.
- databind-only files with no state machines (`string_template`,
  `text_language`, `viewmodel_*`): `is_dynamic` flags them but there is no
  machine to emit — same dead-end the static path always had.

## Known gaps / not done

- **Oracle-vs-live pose diff not run.** Needs an SM observer protocol
  (advance + report state/pose per tick, feed `store.*` writes as inputs);
  `oracle/smprobe.cpp` is the seed. This is the verification the brief
  asks for and it is the next step.
- No authored closed-VM fixture — the existing `solo*`/`sm_conditions`/
  `nested_vm_sync` family covered every implemented feature; authoring one
  is still on the brief.
- Oracle `maxIterations = 100` guard on transition-search loops has no
  emitted equivalent (deep ping-pong would recurse until stack exhaustion
  rather than erroring at 100). Not hit by any corpus file.
- VM `string`/`color`/`enum`/`list`/`symbol`/`asset`/`artboard`/`viewmodel`
  property kinds decode where the instance carries them, but ordering-op
  and cross-kind comparisons beyond the verified comparand rules are
  unexercised.
- `check.py` static regression run was left in-flight at report time
  (untouched path — `router_hsm` change is additive `artboard_size`).

## Files

- `probes/rive-temporal/router_dyn.py` — the slice.
- `probes/rive-temporal/router_hsm.py` — `artboard_size` only.
- `probes/rive-temporal/census_vm.zig` — census tool.
- Emitted fixtures + drivers lived in `/tmp/dyntest/` (scratch, not
  committed).
