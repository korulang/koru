# REPORT — temporal/rive-hsm (nested state machines)

**Verdict: PASS.** Nested-HSM demand is real (168/608 corpus files), the
store-backed importer now emits nested machine trees, and the generated
Koru module matches live rive-cpp on 8 nested schedules plus all prior
flat schedules.

## Census

`probes/rive-temporal/census.zig` decoded all 608 corpus `.riv` files
(koru-rive fixtures + ladder + rive-cpp unit-test assets), zero decode
errors. Files containing user-authored nested components
(`NestedArtboard`/`NestedStateMachine` objects): **168 (28%)** — 527
NestedStateMachine and 448 NestedArtboard objects total. Artboard
nesting depth in the corpus is ≤1 (110 files at depth 1; NSM→artboard
references resolve through `NestedAnimation.animationId`, not object
parentage, so depth was measured on the component chain). Demand is not
near-zero: the leg proceeded on measured demand.

## What landed

- `probes/rive-temporal/router_hsm.py` — tree-mode emit. New
  `Placement`/`Board`/`Machine`/`Node` model walks the scene's nested
  artboard placements, builds the machine tree (`emit_tree`), and
  composes per-machine take-functions (`{node.path}-take-kids`) so
  parent/child handle namespaces cannot collide. Unsupported nested
  constructs (data-bound/stateful/paused/retimed placements, nested
  inputs, non-NSM animations inside nested artboards, cycles) raise
  `ValueError` naming the board — no silent freeze. The flat slot path
  is unchanged and still rejects nested content loudly
  (`compose does not support nested artboards`).
- `probes/rive-temporal/fixtures/nested_vm_sync/` — real captured
  fixture: `scene.rml` authored in the Rive editor, `.riv` captured via
  `rive <dir> --serve=<port>` websocket (no login needed),
  `extract.py` lifts the RVLK frame, decodes, sanitizes CLI scaffolding
  (manifest asset, file-asset contents, RiveCLIBootUp VM, watermark
  artboards) and remaps indices; `nested_vm_sync.kz` is the generated
  module. Shared `go` trigger + `ready` boolean drive three machines:
  Main (root layer) → ChildA/ChildB nested machines.
- `probes/rive-temporal/router_nested_observe.cpp` +
  `router_nested_check.py` + `router_nested_driver.k` — oracle
  harness: per-machine layer-animation + flag rows vs live rive-cpp.

## Oracle results

- `python3 probes/rive-temporal/router_nested_check.py` — **8 nested
  schedules matched live rive-cpp** (shared-VM trigger fires across the
  parent/child boundary, take/reuse/independent-peer/stale-handle
  rejection self-check green).
- `python3 probes/rive-temporal/router_check.py` — flat regression
  green: 8 schedules, pre-advance triggers, 100 timing partitions,
  four-pose graph with second timed edge.
- `python3 probes/rive-temporal/check.py` — untouched path
  (`import_riv.generate`), not affected by this leg.

## The refire divergence — root cause was the observer, not the model

Mid-leg the "refire" schedule diverged: live rive-cpp appeared to
coalesce or swallow repeat `go` trigger fires while Koru fired every
time. Instrumenting rive-cpp (`/tmp` copies only; repo tree clean)
traced it to `File::attachWatermark`: every CLI-built `.riv` carries a
manifest watermark, and while it plays `advanceAndApply` routes each
frame's elapsed to `Watermark::advance` — budgeted against **wall
clock**, so a fast replay stream contributes ~0 s per call and the
pre-roll never ends. Every machine advance ran with `elapsedSeconds=0`
(verified at `NestedArtboard::advanceComponent`): state searches still
ran, so zero-duration transitions and first fires looked correct, but
the 100 ms timed transition sat at `mix=0.00` in `isTransitioning()`
forever, `transitioning-block` marked each later change searched, and
pending fires expired. Releasing the pre-roll
(`instance->watermark(nullptr)` in the observer — a host concern, not
machine semantics) made live match Koru exactly: childB bounced
idle↔mid on every fire. The Koru model was right all along. Both
observers now release the watermark; flat fixtures never carried one,
which is why only the CLI-captured nested fixture diverged. Recorded
as `concepts/frag-rive-cli-watermark-freezes-headless-oracles.md`.

## Sibling oracle status

`koru-rive/probes/hsm/check.py` (hand-written `router.k` vs
`reference.cpp`, untracked scratch in that repo) currently fails at
frontend compile: `KORU161` — `std/store:watch(action)` body references
`main_module` runtime state. Reproduces identically against main koru
and this worktree's koruc (shared `/usr/local/lib/koru/src`), so it is
toolchain drift in the sibling oracle, unrelated to this leg's
diff (probes-only in koru-rivehsm). Flagging for routing; not fixed
here — out of surface.

## Limits (named, per honesty standard)

- Whole-ms linear/step timing only; no wrap, no curves, no
  BlendState/listener/any-state-exit semantics beyond what the fixture
  exercises. Corpus depth ≤1 observed; deeper nesting is unmeasured.
- Nested machines must be direct placements of scene artboards; the
  nested artboard itself must be unbound, unpaused, unretimed.
- `rive-cpp` sibling tree carries one unrelated tracked modification
  (`src/artboard.cpp` draw-visitor guard, another session's WIP) —
  untouched; all tracing lived in `/tmp` object overlays.

## World Model

Signals: census.jsonl (608 records), instrumented SMI/NestedArtboard
traces, oracle schedule diffs — the watermark finding came from a
signal (elapsed=0 at component boundary) contradicting the expected
model, not from code reading alone.

## Membrane

Evolution: `concepts/frag-rive-cli-watermark-freezes-headless-oracles.md`
— new frag, the CLI-watermark pre-roll trap for headless rive-cpp
oracles.
