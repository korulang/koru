# REPORT — VM-instance / Solo runtime surface

Scout commission: arbiter seat t1qh, `scout/vm-runtime-surface`, READ-ONLY.
Worktree `/Users/larsde/src/koru-vmsurface` @ `scout/vm-runtime-surface` (off main `b1671adb9`).
No code changed. Census data: `/tmp/vm-scout/census.jsonl` (608 .riv files, per-file object histograms).

## Verdict

**(b) several arcs — and the surface splits by stratum, not by feature.** The
importer can own a bounded *static* slice (closed VMs, Solo collapse, settle-time
listener writes — the pattern `router_hsm.py` already proves), but the corpus's
real VM files (131 of 608 carry a live VM runtime surface) need *open-world*
mutation — listeners on VM change, two-way binds, dynamic lists — that only a
runtime can express. That runtime already exists consumer-side:
`~/src/koru-rive/rive/index.kz` (~18k lines) implements the read/eval path and
names its own next slices. Recommendation: importer arc for the static slice,
then consumer-side arcs in `index.kz` for dispatch/bind-back dynamics. Do **not**
build a third runtime inside generated `.kz`.

---

## 1. Census

Method: `census.zig`/`census2-4.zig` in `probes/rive-temporal/` walk the .riv
object stream per file and histogram `typeKey`s into `census.jsonl`. Presence
counts, not exercised-behavior counts — a file can carry VM objects its state
machines never read. Co-occurrence below is the honest "runtime-relevant" view.

### Corpus totals (608 files: koru-rive assets + rive-cpp unit tests + fixtures)

| Feature class | Files | Objects |
|---|---|---|
| ViewModel* (defs + instances, all kinds) | 375 | ~30k |
| ViewModelInstance\* (Number 6326, Boolean 5221, base 4848, …) | — | bulk of VM mass |
| StateMachine + VM objects co-located | 317 | — |
| **VM runtime surface** (VM + SM + VM condition/listener/bind) | **131** | — |
| DataBind-ish objects (DataBindContext, BindableProperty*, DataBindPath) | 271 | DataBindContext 3312 |
| TransitionViewModelCondition / comparator | 91 / 89 | 1547 / 1578 |
| ListenerViewModelChange / StateMachineListener(Single) | 97 / (374+107 objs) | 330 |
| Solo | 48 | 175 |
| ArtboardComponentList / VM List / VM Artboard | 109 | — |
| Component listeners (Bool/Trigger/Number/FireEvent changes) | 70 | — |
| Trigger conditions (TransitionTrigger/ValueTrigger) | 50 | — |
| Scripted surface (ScriptAsset, Scripted*, ListenerInputType*, DataConverter) | 34 | — |
| KeyFrameCallback | 19 | 39 |
| Event objects | 32 | 56 |

Top object classes by file coverage (from the histogram): LayoutComponent
(3351 objs / 287 files) dominates file counts but is layout, not VM. The VM
mass is concentrated: `databind_viewmodel.riv`, `hunter_x_demo.riv`,
`component_stateful_vm_instance*.riv`, `component_list_*.riv`,
`data_binding*.riv`, `custom_property_*.riv`, `bidirectional_*.riv` in
`rive-cpp/tests/unit_tests/assets/`.

### The actionable subset — `~/src/koru-rive` (12 files)

| File | Live VM surface |
|---|---|
| `ladder/databind_viewmodel.riv` | flagship: ListenerViewModelChange + StateMachineListenerSingle + VM trigger + BindablePropertyTrigger + DataConverterTrigger + ScriptAsset + 5 DataBindContexts + NestedArtboard SM |
| `ladder/hunter_x_demo.riv` | ListenerBoolChange×2 + StateMachineListenerSingle×2 + 11 SMs/12 layers + Nested* (Bool/Trigger/SM) + VM String/Number/ViewModel props |
| `ladder/component_stateful_vm_instance.riv` | stateful ViewModelInstance inside NestedArtboard (per-placement VM scope) + 3 DataBindContexts |
| `ladder/artboard_list_overrides.riv` | ArtboardComponentList + per-row overrides + VM List + SymbolListIndex |
| `fixtures/vmlist/rive_smoke.riv` | ArtboardComponentList + VM List + Color props |
| `fixtures/emptybind`, `gradients`, `scroll_view` | Solo + ViewModel + NestedStateMachine (no VM conditions — static-ish) |
| `fixtures/sm_conditions` | Solo + SM trigger/bool/number inputs (no VM props) |
| `ladder/zombie_skins.riv`, `multiple_state_machines.riv`, `nested_artboard_opacity.riv`, `two_bone_ik.riv` | SM/Nested only, no VM runtime |

Every koru-rive product fixture except the last four exercises *some* VM/Solo
runtime semantics. This is not an edge case.

---

## 2. Mechanism map — what live rive-cpp does

Sources: `/Users/larsde/src/koru-rive/rive-cpp/src/` (+ `include/rive/generated/`).

### 2.1 VM instance data plane

- **Values**: `ViewModelInstanceValue` subclasses (Number/Boolean/String/Color/
  Enum/Trigger/List/Symbol/Asset/Artboard/ViewModel) live in
  `ViewModelInstance::m_PropertyValues` (`viewmodel/viewmodel_instance.cpp`).
  Each maps a `ViewModelProperty` (schema, propId 554→property) to a runtime
  value object. `ViewModelInstanceViewModel` holds a
  `referenceViewModelInstance` — the nested-VM edge.
- **Change propagation** (`viewmodel_instance_value.cpp`): a process-global
  atomic `s_changeSequence` (line 118) bumps on every `onValueChanged()`
  (line 181). One number lets a state machine ask "what changed since my last
  search" (`latestChangeSequence()`). Delegates (`ViewModelValueDependent`)
  are notified through a copied list with `delegating`/`deferring`/
  `pendingDelegation`/`delegatesChanged` flags guarding re-entrancy and
  deferred flush (lines 139–234). `registerSymbol` maps values to SymbolTypes
  for fast condition lookup.
- **Paths**: `DataContext::getViewModelProperty(path)` /
  `getRelativeViewModelProperty` (`data_bind/data_context.cpp:431-474`) walk
  the context's instance list, then the parent context; each hop resolves a
  property name→value, and `ViewModelInstanceViewModel` hops continue into the
  referenced instance. `instanceForSlot`/`mainViewModelInstance` (lines 236,
  283) handle slot-keyed and default instances. `File::createViewModelInstance`
  (`file.cpp:2433+`) materializes instances from ViewModel defs, with
  per-file instance caps and deferred decode.
- **Trigger fire**: `ViewModelInstanceTrigger::fire()` =
  `propertyValue(propertyValue()+1)` (`viewmodel_instance_trigger.hpp:32-36`) —
  a monotonic count, never reset. `propertyValueChanged()` adds
  `ComponentDirt::Bindings` (wakes the bind graph) AND `onValueChanged()`
  (bump sequence + delegates). Consumers see "a fire" as a sequence-window
  event, not a boolean.

### 2.2 Data binding

- **Object**: `DataBind` (`data_bind.hpp`, typeKey 446) = source↔target edge.
  `DataBindContext` (typeKey 447, `data_bind/data_bind_context_base.hpp`)
  adds `sourcePathIds` (prop 588, varuint list). `DataBindBase` props:
  `propertyKey` 586, `flags` 587, `converterId` 660 (`data_bind_base.hpp:22-24`).
  Source/target resolve to Core objects or VM values; direction lives in
  `DataBindFlags` (ToTarget / ToSource / SourceToTargetRunsFirst).
- **Refresh**: `DataBindContainer::updateDataBinds` (`data_bind_container.cpp:
  321-423`) drains three queues per pass — `persisting` (polled binds),
  `dirtyToSource` (push-driven target→source, processed FIRST so source values
  land before dependents), then `m_dirtyDataBinds` (source→target). Re-entrant
  adds/removes/deletes defer through `pending*` lists; `addDirtyDataBind`
  (472-505) keeps toSource binds out of the plain dirty list. Called per frame
  from `StateMachineInstance::advance` and per `updatePass` on the artboard.
- **Direction**: `updateSourceBinding`/`reconcileDirt`/`bindFromContext`
  (`data_bind.cpp`) resolve the source path through the DataContext and write
  the target bindable property (or vice versa). Converters (`DataConverter*`,
  incl. `DataConverterNumberToList` 568, `DataConverterTrigger`) transform
  values in-flight.

### 2.3 SM conditions on VM values

- `TransitionViewModelCondition` (`transition_viewmodel_condition.cpp`):
  comparators pair **left then right in file order**; `initialize()` (1187+)
  intersects comparator kinds into a typed `ConditionComparison`
  (Number/Boolean/String/Color/Enum/Trigger/Asset/Artboard/ViewModel/Self).
  Special forms: right=Self comparator → `ConditionComparisonSelf` (bindable
  changed-flag); VM-trigger bindable + value-trigger right → Self.
  `readsPendingChange`/`readsComponentTrigger`/`readsObjectProperty`
  (1137-1185) classify which conditions need the change-sequence window vs a
  plain read — the per-layer baseline optimization in `advance()`.
- Comparand kinds observed in corpus: 479 `TransitionPropertyViewModelComparator`
  (VM property read), 667 `TransitionPropertyComponentComparator` (live Core
  property read off `artboard->resolve(objectId)` — animated/posed value, not
  static), 473/447 bindable+DataBindContext chains (VM resolution path, NOT
  comparators), literals 481 bool / 483 color / 484 number / 485 enum / 486
  string / 505 trigger / 593 self / 602 asset / 630 artboard.

### 2.4 Listeners / events

- `StateMachineListener(Single)` owns `m_actions` (`listener_action`s);
  `performChanges` (`state_machine_listener.cpp:240-264`) wakes the row and
  runs each action with a `ListenerInvocation`.
- **Listener actions are bindable writes**: `ListenerViewModelChange::perform`
  (`listener_viewmodel_change.cpp`) resolves the listener's
  `BindableProperty*` instance via `stateMachineInstance->bindablePropertyInstance`
  (SMI:6846 — a per-instance registry built from bindables+their binds,
  `bindableDataBindToSource/Target` 6857/6873), optionally injects an input
  value (pointer/key/text/focus/gamepad via `ListenerInputValue`), then calls
  `dataBind->updateSourceBinding(true)` and dirties the to-target bind. **The
  listener never touches the VM directly — it writes a bindable and lets the
  bind graph propagate.** Elegant: one mechanism serves listeners, transitions,
  and host writes.
- `ListenerBoolChange::perform` (`listener_bool_change.cpp`) is the simple
  case: writes `SMIBool`/`NestedBool` value (0/1/toggle) on the bound input —
  state-entry actions that set sibling inputs.
- Dispatch: `applyEvents()`/`applyPendingReports` (`state_machine_instance.cpp:
  5285`, 6826-6844) deliver `reportedEvents` + `reportedListenerViewModels`
  through `notifyEventListeners`/`notifyListenerVMs`, capped at 100 passes —
  listener writes can queue more reports anywhere in the tree, so passes run
  to quiescence.
- `ListenerViewModel` (SMI ~3100-3335) binds
  `StateMachineListenerSingle.dataBindPath` + `ListenerInputTypeViewModel.
  dataBindPath` to VM props as `ViewModelValueDependent`s — a VM change on a
  listened property reports the listener VM, which `applyEvents` turns into
  `performChanges`.

### 2.5 Solo / activation

- `Solo` (`solo.cpp`, prop 296 `activeComponentId`): the active child resolves
  via `artboard()->resolve(activeComponentId())` — an **m_Objects index**,
  not a stable id. `propagateCollapse` collapses every non-active
  solo-set member except constraints, clipping, layer mask, focus, and
  semantics (`isSoloSetMember` exclusions). `updateByIndex`/`updateByName` let
  data binds and scripts retarget the active child; `getActiveChildIndex/Name`
  read it back. Collapse is a *render/update* gate — the subtree still exists.
- `NestedStateMachine` (`nested_state_machine.cpp:16-21,263-275`): delegates
  `advance` to its own `StateMachineInstance`, and accepts
  `bindViewModelInstance`/`dataContext` — **a nested SM carries its own VM
  scope**, mounted into the parent's artboard.
- `Artboard::advance` (`artboard.cpp:3000-3014`): `advanceInternal` runs every
  `m_advancingComponents` (SMIs, nested artboards, animations) then
  `advanceDataBinds`; `updatePass` then runs `updateDataBinds()` →
  `updateComponents()` and repeats the bind pass if components changed. Frame
  order: **advance all → apply binds → update components → re-apply binds if
  dirty**.

---

## 3. Existing Koru surfaces

Three distinct surfaces exist today — the gap analysis needs all three.

### 3.1 Emitted modules (`import_riv.py` + `router_hsm.py` → `.kz`)

The temporal arc's contract, proven on the router family
(`probes/rive-temporal/fixtures/nested_vm_sync/nested_vm_sync.kz`):

- `~std/store:new(tree0, capacity: 8)` — one store per nested tree; fields mix
  machine state (`state, pending, duration, phase, finish`) with VM-derived
  flags (`flag` = the child's `sync` Boolean, propagated root-ward by settle
  writes).
- Per-machine tors `*-spawn/-tick/-select/-settle/-step/-take/-pose`, tree
  compose tors, and pub entry points: `main.create` (spawn+insert),
  `main.take`, `main.store.<sm>.go` (fire: `pending: 1`),
  `main.store.<sm>.ready` (flag read), `main.hsm.<sm>` (advance — unrolls
  settle to quiescence, ~6 iterations vs ref's 100 cap, then pose).
- `import_riv.py` already decodes: Solo prop 296 `activeComponentId` as a
  DISCRETE field (animated step evaluator only), VMInstance Boolean/Color/
  Number/Trigger property keys, KeyFrameCallback kinds, and emits the
  `~std/store` + `~tor` skeleton above.
- `router_hsm.py` lowers one .riv VM router to named store+HSM declarations;
  transitions limited to 0-or-1 guard + ≤1 Boolean write; no exit actions,
  no interruption. Everything runtime beyond that was deliberately deferred.

### 3.2 Consumer-side interpreter (`~/src/koru-rive/rive/index.kz`, ~18k lines)

A Koru-native .riv runtime: parses the object stream itself, holds the `Riv`
object graph, evaluates per frame against oracle goldens
(`oracle/goldens/corpus/`, comparator `oracle/tier1_compare.py`). Host API is
per-handle and R1-clean: `open`, `vm.bind`/`vm.bindab` (bind a VM instance to
an artboard/scope), `vm.set` (write a scalar VM property in place — eval
re-reads props every ops call), `input.fire` (SM input schedule,
`name:value@frame`; trigger inputs are edge events consumed on their own
frame, matching ref). Already implemented:

- **SM conditions**: full 482 comparator pairing incl. 479 VM-property and
  667 component-property comparands, Self/trigger special cases, op enum —
  landed per `VMSTATE.md` UPDATE 9–14; all 8 target fixtures 30/30 at last
  update.
- **Solo**: `soloActiveObj` (prop 296 → m_Objects index) + collapse gating —
  "only the activeComponentId child renders" (line ~13767).
- **Data binds (read direction)**: `bindListFor` (446/447 → nearest-preceding-
  bindable, matching `file.cpp`'s `lastBindableObject`), `boundStaticProp`
  resolving `sourcePathIds` → VM instance → scalar with three scopes
  (component-list row `g_rowVmid/g_rowInstOrd`, nested-instance
  `g_instVmid/g_instObj`, global `r.vm_bound`); flags bit4 NameBased and
  converterId parsed; `artboardRefsVm` mount-driven scoping.
- **Component lists**: `listRowItems` — ArtboardComponentList pk=800 bind →
  VM List → contiguous 427 row items, plus `DataConverterNumberToList`
  synthesis (N rows of fresh default instances).
- **Nested inputs**: NestedBool/NestedTrigger children of NestedStateMachine
  feed the mounted SM's inputs per advance (lines ~4539, ~17183).
- **Advance**: `advanceInstanceTree`/`advanceRowState`/`advanceApplyInstance`
  drive per-row SM ticks (`g_cframe` row-local timebase).

Residual (named in-file or evident):

- **Listener dispatch** — pointer-input channel comment says "No eval
  consumer yet — slice 2 adds listener dispatch" (line ~4679); no
  `performChanges` equivalent for StateMachineListener(Single)/
  ListenerViewModelChange/ListenerBoolChange/ListenerFireEvent/
  KeyFrameCallback/ScriptedListenerAction found. SM *input* schedule exists;
  listener *actions* do not.
- **To-source binds** — `boundStaticProp` is source→target read only;
  bindable→VM write-back (exactly what `ListenerViewModelChange.perform`
  does via `updateSourceBinding(true)`) absent.
- **VM trigger pending semantics** — `vm.set` writes scalar props; no
  `ViewModelInstanceTrigger` fire()/count or change-sequence window model;
  SM trigger *inputs* have edge semantics, VM triggers read as plain values.
- **Dynamic lists** — rows resolve statically per eval; no runtime
  add/remove/virtualization.
- **Converters** — only NumberToList; formula/string-template/data converters
  fail closed.
- **Events** — StateMachineFireEvent/FireTrigger/FireAction entry-exit
  actions not dispatched; audio/open-url events absent.
- **Scripts** — ScriptAsset/ScriptedDrawable/ScriptedTransition/
  ScriptedListenerAction recognized in schema, not executed (correctly —
  scripting runtime is out of scope).

### 3.3 koru_std primitives

- `std/store` (`store.kz` + `store.{insert,take,stored,watch,…}.kz`): typed
  row stores — `new`/`insert`/`stored`/`take` custody ops, the substrate all
  emitted modules use. **`std/store:watch(name)`** (`store.watch.kz:14-296`)
  is a comptime transform that splices watch bodies into the store's shared
  `__store_write_<name>` subflow — i.e., **every write to that store, from any
  tor in the program, runs the watch bodies**. Purity gate: bodies may touch
  stores/comptime only, cannot read enclosing-flow runtime state ("bind it
  through a store or react at a write site", line 241). Top-level placement
  only (nested watch refused, line 251); ordering wall — watch must follow
  the store's `new` in source (line 290). This is the closest Koru-native
  analogue of rive-cpp's delegate/change-propagation: a write-side reaction
  bus at store granularity. Whether it suffices for "VM prop write → enqueue
  listener invocations" is **unmeasured** — the purity rules may force the
  reaction to be another store write, which is actually the right shape
  (listener queue = store rows).
- `std/tracker` (`tracker.kz`): timed action columns + sampled value columns
  with `enter`/`advance(prev,curr)` marker delivery — the temporal arc's
  lowerer; orthogonal to VM semantics but the natural home for
  "on-tick" consumer logic.
- `std/taps` (`taps.kz`): comptime observation of flow transitions —
  instrumentation, not runtime listeners.
- `std/channel` (`channel.emit/receive/…`): coroutine message channels —
  plausible host→runtime event ingress, unmeasured for this use.
- `std/signal` is DSP (fft/convolution) — **not** event signals; ruled out.
- `fs.watch` is filesystem watching — irrelevant.

---

## 4. Gap analysis

| Feature class | rive-cpp mechanism | Emitted `.kz` today | `index.kz` today | Missing Koru surface |
|---|---|---|---|---|
| VM instance as mutable bag | `m_PropertyValues` + get/set by id/name/path | store fields, closed set only (Boolean `flag` etc.) | Riv objects + `vm.set` scalar write | emitted: full value-type decode→schema + `vm.get/set/fire` pub tors |
| Change notification | `s_changeSequence` + delegates + dirt flags | none — host calls `advance` blindly | none — stateless re-eval each frame (correct, O(scene)) | emitted: `std/store:watch` on VM store (unmeasured); interpreter: none needed if re-eval stays cheap |
| Transition VM conditions | comparator pairs + change-window baselines | settle-time closed guards only | full 482 eval incl. 479/667/Self | emitted: open conditions need runtime search — likely stays consumer-side |
| Listener dispatch | `performChanges` → bindable writes → bind graph | settle-time Boolean writes only | absent ("slice 2") | interpreter arc; emitted: `store:watch`→action-store shape possible |
| Two-way binds | `DataBind` ToSource/ToTarget + converters + ordered queues | none | source→target read only | interpreter arc (toSource + `ListenerViewModelChange` semantics); converters mostly out of scope |
| Solo activation | `activeComponentId`→resolve + propagateCollapse | prop 296 animated keys only; data-bound Solo undecoded | `soloActiveObj` + collapse | emitted: decode data-bound variant → store field + collapse gate; interpreter: done for read path |
| Nested SM VM scope | per-NSM `bindViewModelInstance`/`dataContext` | tree-scoped stores (per-tree `treeN`) | `g_instVmid/g_instObj` scope + `artboardRefsVm` | emitted: extend per-tree store schema; interpreter: mostly done |
| Component lists | VM List → row instances, add/remove/virtualize | none | static row resolution + NumberToList | both: dynamic rows are a runtime feature — consumer-side |
| Events / callbacks | reportedEvents + KeyFrameCallback + FireEvent actions | none | input schedule only | consumer-side arc; scripts never |
| Host API | `viewModelInstance->propertyValue(name)`, `fire()` | `main.store.*.go/ready` per-SM conveniences | `vm.bind/set`, `input.fire` per-handle | emitted: generalize `go/ready` to per-property tors |

The pattern: **everything read-only and static is already covered on both
surfaces; everything mutable and open is covered nowhere in emitted code and
partially in the interpreter.**

---

## 5. Recommendation — several arcs, split by stratum

Steelmen first.

**(a) One bounded arc — "VM data plane in emitted modules"**: decode all
ViewModelInstance* value types into the store schema and emit
`vm.get/set/fire` pub tors per instance. Bounded, mechanical, oracle-able
against `observe_tracks`/`observe_discrete`. Weakness: a write-only API with
no consumers — no conditions read it at runtime, no listeners fire, no scene
reacts. Alone it ships infrastructure without a user. It becomes valuable
only as the substrate for arc 1b.

**(b) Several arcs — the stratum split**: the evidence says the surface is not
one thing. Arc 1 (importer, bounded): the *static* slice — full VM decode,
Solo data-bound `activeComponentId` → store field + collapse gate,
settle-time listener writes (ListenerBoolChange/TriggerChange/NumberChange —
all "on entering state X write input Y", expressible in `settle` today),
NestedBool/NestedTrigger overrides. This covers the closed-VM corpus subset
and extends the proven router pattern. Arc 2 (consumer, `index.kz`): listener
dispatch — the file itself names it "slice 2"; substrate (bindables, scoped VM
resolution, input schedule) is in place; goldens exist. Arc 3 (consumer):
toSource binds + `ListenerViewModelChange` semantics (bindable write →
`updateSourceBinding` → VM prop) — the interpreter's bind graph is read-only
today; giving it write-back is the same shape as its existing path
resolution. Arc 4 (either/both, later): dynamic component-list rows, events,
converters — each independently sizable; scripts stay out.

**(c) Mostly consumer-side — the importer shouldn't own it**: steelman is
strong. `index.kz` already implements ~70% of the read/eval path and is the
only surface that can express open-world mutation; the emitted path can never
host listeners-on-change or two-way binds without generating a mini-rive-cpp
— `store:watch` helps but its purity rules (no enclosing-flow state, top-level
only, store-granularity) make it a fit for "enqueue a listener row", not a
general delegate bus. If the product direction is the Koru-native runtime,
importer-side VM work beyond the static slice is throwaway for open files.

**Verdict: (b).** Not (a) alone — the static slice without dispatch ships an
API nobody calls, and the corpus's flagship files are open systems. Not (c)
alone — 317 files carry VM+SM objects and the router-family lowering pattern
is proven; abandoning the static slice leaves real coverage on the table and
duplicates effort the interpreter would have to redo in a second runtime.
The split is honest: **importer owns what is decidable at import time
(closed VMs, Solo collapse, settle-time listener writes); the interpreter
owns what is only decidable at runtime (dispatch, write-back, dynamic
structure).** Arc 1 is bounded and can start immediately; arcs 2–3 are
independent consumer commissions with existing goldens.

If only one arc gets commissioned next: **arc 1 — static VM/Solo lowering in
`router_hsm.py`/`import_riv.py`** (full value-type decode, data-bound Solo,
settle-time listener writes), oracle = the `solo*`/`sm_conditions`/
`nested_vm_sync` family plus a new closed-VM fixture. It is the smallest
slice that moves corpus coverage and it de-risks the stratum boundary before
the consumer arcs spend interpreter effort.

---

## Appendix — key citations

rive-cpp (`/Users/larsde/src/koru-rive/rive-cpp/`):
`src/viewmodel/viewmodel_instance_value.cpp` (changeSequence/delegates),
`src/viewmodel/viewmodel_instance.cpp`, `src/viewmodel/viewmodel_instance_trigger.hpp:32-36`,
`src/data_bind/data_bind.cpp`, `src/data_bind/data_bind_container.cpp:321-505`,
`src/data_bind/data_context.cpp:236-474`,
`src/animation/state_machine_instance.cpp` (advance ~5629, applyEvents 5285,
applyPendingReports 6826, bindable* 6846-6887, ListenerViewModel ~3100),
`src/animation/listener_viewmodel_change.cpp`, `listener_bool_change.cpp`,
`state_machine_listener.cpp:240-264`,
`src/animation/transition_viewmodel_condition.cpp` (1070-1239),
`src/animation/nested_state_machine.cpp`, `src/solo.cpp`,
`src/artboard.cpp:2929-3014`, `src/file.cpp:2433+`,
`include/rive/generated/data_bind/data_bind_base.hpp` (446; props 586/587/660),
`data_bind_context_base.hpp` (447; prop 588).

Koru consumer (`/Users/larsde/src/koru-rive/`):
`rive/index.kz` — `bindListFor` ~2415, `boundStaticProp` ~2430,
`smCondVmValue` 2714, `smCondComparatorValue` 2790, `soloActiveObj` 7352,
collapse ~13767, `findVmInstance`/`vmInstancePathWalk`/`vmValueInScope`
~9534-9599, `listRowItems` ~10290, `advanceInstanceTree` 15031,
`advanceRowState` 15059, `vm.bind`/`vm.bindab`/`vm.set` ~11670-11720,
`input.fire` ~11766, SM listener eval ~4623-4702, nested inputs ~4539/17183.
State doc: `VMSTATE.md` (UPDATE 9-14 = comparator pairing + autoplay flip,
8/8 fixtures 30/30).

Koru std (`koru_std/`): `store.watch.kz` (whole file — splice semantics),
`store.{insert,take,stored,new}.kz`, `tracker.kz` (header contract),
`taps.kz`, `channel.emit.kz`, `signal.kz` (DSP — ruled out).

Importer (`probes/rive-temporal/`): `import_riv.py` (DISCRETE_FIELDS prop
296, VMInstance keys, KeyFrameCallback kinds), `router_hsm.py` (settle
constraints), `check.py` + `observe_{discrete,tracks,callbacks}.cpp`
(oracle), `fixtures/nested_vm_sync/nested_vm_sync.kz` (emitted shape).
