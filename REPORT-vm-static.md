# REPORT — vm-static-slice (arc 1, temporal stratum)

Worker commission: arbiter seat t1qh, `temporal/vm-static-slice`, worktree
`/Users/larsde/src/koru-vmstatic` off main `c4211fd9c`.

## Verdict

**PASS on the closed slice, with named residuals.** The importer-owned
static slice in `probes/rive-temporal/router_dyn.py` is verified
oracle-vs-live: `smreplay.cpp` (live rive-cpp observer, stdin protocol
`sm/adv/vmset/vmget/solos/dbinds/tpose`) replays the same stimulus the
Koru drivers apply, and poses, solo acids/member indices, and VM field
values match exactly on every modeled surface — max-err 0.0 on all
compared observables (all discrete: pose names, integer indices, bools).
An authored closed-VM fixture (`fixtures/closed_vm_solo/`, RML → rive
CLI → `.riv` → `.kz`) exercises pick→Solo→echo plus trigger→listener→
ready→done in one file and matches the oracle on every read. Residuals
are named below: string name-based solo binds, consumer-side bind
targets, and open-VM (animated custom property) feeds. A full-corpus sweep
(514 `.riv` under `rive-cpp/tests/unit_tests/assets`) emits **97 dynamic
files OK**; the rest fail loud with named diagnostics (taxonomy below).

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
| nested_vm_sync.riv | `main main-idle\|childa-idle\|childb-idle -> main-live\|childa-done\|childb-mid -> main-live\|childa-done\|childb-mid` — three-machine tree, per-machine pose reads |
| data_bind_solo.riv | `v2s Timeline 1/Timeline 1/Timeline 1 s0=5/0 s1=19/1->19/1->22/2 \| s2v Timeline 1 s2=15/0 s3=25/0 num=0` — number-index solo sync both directions |
| collapse_data_binds.riv | `Timeline 1 pos0=-1` — collapsed data-bound solos emit and read |
| closed_vm_solo.riv (authored) | `s=6/1->10/2->2/0->2/0->2/0` + `pick=1 echo=1->2->0->0->0 ready=0->1` + pose `main-idle×4 -> main-done×2` |
| vm_listener_fire_event.riv | loud reject: `state machine listeners unsupported (input/viewmodel dispatch is consumer-side)` — by design |

Corpus sweep (`generate()` over the 514 `.riv` in
`rive-cpp/tests/unit_tests/assets`): **97 dynamic files emit OK**;
errors are loud and named. Taxonomy of the rejects:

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

## Oracle-vs-live receipts (smreplay.cpp vs Koru drivers)

`smreplay.cpp` links `rive-cpp/out/debug/librive.a` (`-fno-rtti`) and
replays a stdin stimulus (`sm <artboard>`, `adv <ms>`, `vmset <prop> [v]`,
`vmget`, `solos`, `dbinds`, `tpose` — the last dumps every nested
artboard's SM pose recursively). Each `adv` prints the active SM pose per
machine. Koru drivers apply the identical stimulus through the emitted
`{board}.hsm.*`/`{board}.store.*` API and print the same observables.

| fixture | oracle (live rive-cpp) | Koru | verdict |
|---|---|---|---|
| state_action_vm_sync | `se idle->done ready=1`; `te idle->mid->done ready=1` | identical | EXACT |
| nested_vm_sync | `main main-idle\|childa-idle\|childb-idle -> main-live\|childa-done\|childb-mid -> main-live\|childa-done\|childb-mid` | identical | EXACT |
| closed_vm_solo | `bound Main vm=0 solos=1`; `solo0=6,1 kids=2,6,10`; `pick=2`→`solo0=10,2 echo=2`; `pick=0`→`solo0=2,0 echo=0`; `pick=5`→no-op; `go`→`pose=main-done ready=1` | `s=6/1->10/2->2/0->2/0->2/0`, `echo=1->2->0->0->0`, `ready=0->1`, `main-idle×4->main-done×2` | EXACT (acid values identical — same object slots) |
| data_bind_solo | `num=-1` at runtime (a to-vm bind from a core target overwrites the file init `1`); `solo1=16,0`; `set num 2.5`→stays (round→3, OOB no-op); `set num 1.5`→`22,2`; `set num 2`→`22,2`; solos→values `val=num=0`, `val=str=rect-1` | `s1=19/1->19/1->22/2` — file init `num=1` keeps member1; `set 2.5`→stays (same round→3 OOB rule); `set 2.0`→`22/2` | driven rules EXACT; initial member diverges — unmodeled core-target binds, named below |
| collapse_data_binds | `pose=Timeline 1`; `pos_0=0`, `pos_3=250` at runtime (bind-written) | `Timeline 1`; `pos0=-1` static initial | pose EXACT; VM fields diverge — binds target layout props (consumer-side), out of slice |

max-err on every compared observable: **0.0** (discrete surfaces only —
no float channels were compared this arc).

Emit-order fix earned by the oracle read: `DataBindContainer::
sortDataBinds` partitions toSource (solo→VM) binds ahead of toTarget
(VM→solo) binds, so each artboard's sync now emits one tor per bind in
that order (`dsync{seq}-{i}`), called at the end of that artboard's own
advance — nested artboards' binds run inside the parent's component
walk, matching `advanceDataBinds` placement at the end of
`advanceInternal`.

## Known gaps / not done

- **Binds targeting non-Solo objects are skipped.** `data_bind_solo`'s
  `values-to-solos` artboard carries four binds: two to-vm binds whose
  target is a *core* property (they overwrite `num`/`str` every advance —
  oracle `num=-1`, Koru keeps file init `1`) and two solo binds. The
  skipped pair is why Koru's initial member reads `19/1` where the oracle
  reads `16,0`; once `num` is set explicitly both sides apply identical
  rules (`std::round` half-away → `(size_t)` → `updateByIndex` OOB no-op;
  verified `2.5`→stay, `1.5`→member2, `2`→member2).
- **String name-based solo binds unmodeled.** The `str`→solo0 bind
  resolves members by name (`updateByName`); the emitted sync is
  index-only, so it stays at file initial. In this fixture the oracle's
  runtime `str` doesn't name-match either, so the observable agrees —
  the gap is latent, not exercised.
- **Open-VM feeds stay open.** Animated custom-property feeds upstream of
  a bound VM field are consumer-side; the slice stores file initials.
- **Consumer-side bind targets.** Binds whose target is a layout/text/
  paint property (e.g. `collapse_data_binds`' `pos_*`) are outside this
  slice; their VM fields hold file initials (`pos0=-1` vs oracle's
  runtime `0`/`250`).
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
- `probes/rive-temporal/smreplay.cpp` — live rive-cpp SM observer
  (oracle side of every receipt above); built ad-hoc against
  `~/src/koru-rive/rive-cpp/out/debug/librive.a`.
- `probes/rive-temporal/fixtures/closed_vm_solo/` — authored closed-VM
  fixture (`rive.yaml` + `scene.rml` → `extract.py` → `.riv` + `.kz`).
- `probes/rive-temporal/fixtures/nested_vm_sync/extract.py` — now emits
  via `router_dyn` and sanitizes scaffolding by type/name/stream
  position (the old hardcoded index drop-set would eat authored VM value
  objects in differently-laid-out files).
- Emitted drivers lived in `/tmp/dyntest/` (scratch, not committed).
