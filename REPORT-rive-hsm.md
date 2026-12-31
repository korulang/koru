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

---

# LEG 2 — eased/nonlinear keyframe tracks (arbiter t1qh part 2)

**Verdict: PASS.** Eased and fractional-time tracks now import and match
live rive-cpp: 1,080 property samples across 9 assets + one byte-level
edit, max error 0.000012.

## Census (demand)

Slot-corrected census (`census4.zig`, 608 files): **36 files** carry
eased/nonlinear `Node.x`-family keyframes — `CubicEaseInterpolator` on
34, `ElasticInterpolator` on 9 (props 16/17 scale, 15 rotation, 18
opacity). Non-`Node.x` animated-property demand is larger
(StraightVertex, FileAssetContents, SolidColor, CubicDetachedVertex,
PointsPath) and remains future work — named, not silently skipped.

## What landed

- `probes/rive-temporal/import_riv.py`
  - `tracks()` resolves `interpolatorId` (KeyFrameDouble prop 69)
    against the artboard's slot-id space (`interps` map over objects
    ending in `Interpolator`), decodes `CubicEaseInterpolator`
    (props 63–66 = x1,y1,x2,y2; defaults 0.42/0/0.58/1) and
    `ElasticInterpolator` (props 405–407 = easing/amplitude/period;
    defaults 1/1/1), and emits key tuples `(ms, value, mode, interp)`
    with `ms = frame * 1000.0 / fps` as f64 — 60 fps assets keep
    fractional boundaries (e.g. 466.666… ms) instead of rounding onto
    a millisecond grid. Segment modes widened to rive's
    `interpolationType` set (0 hold, 1/2/4 interpolate); anything else
    still refuses loudly.
  - `generate_tracks()` classifies per property: uniform same-mode,
    interpolator-free, whole-millisecond columns stay `std/tracker`
    (`linear`/`step` keywords as before); everything else emits a
    `tor eval-{i}-{prop} { ms: f64 } -> f64` nested-if evaluator that
    reproduces `KeyedProperty::apply` exactly — a key's own value at
    its exact millisecond (never `eased(0)`, which matters for elastic
    amplitude>1), hold segments constant, interpolation strictly inside
    open segments with the LEFT key's interpolator.
  - Easing math lives in a `.kz` sibling (`{stem}.kz`, written by
    `check.py`/`--track` mode): f32 ports of
    `cubic_interpolator_solver.cpp` (11-sample spline table, Newton
    x4, binary-subdivision fallback x10 — iteration counts matched to
    the reference) and `elastic_ease.cpp` (easeIn/easeOut/easeInOut,
    amplitude<1 blend, period==0 → 0.5). f32 throughout keeps results
    inside `reversal.LIMIT` of the f32 oracle.
- `probes/rive-temporal/router_hsm.py` — `compose()` unpacks the new
  `(source, ease)` tuple and raises `ValueError("compose does not
  support eased tracks")` rather than silently dropping easing on the
  slot path.
- `probes/rive-temporal/check.py` — writes `{stem}.kz` when the ease
  companion is non-empty; sparse-fixture pin now asserts fractional
  key times survive as real boundaries; four eased `TRACK_CASES`
  added: `bankcard` (elastic, scale/opacity), `spotify_kids_demo`
  (cubic+elastic, all six transform props), `rewards_demo` (cubic+
  elastic), `hunter_x_demo` (elastic).

## Oracle results

- `python3 probes/rive-temporal/check.py` — **Headless comparison
  passed**: 1,080 eased/linear property samples vs live rive-cpp
  (`observe_tracks.cpp`, `watermark(nullptr)` headless), max error
  0.000012; router schedules, 100 timing partitions, asset-edit
  mutations and reversal motion cases all still green.
- Semantics verified against source, not just samples:
  `keyed_property.cpp` (`closestFrameIndex` exactOffset=0 → exact key
  times take the key's own value; `interpolationType()==0` holds),
  `keyframe_double.cpp` (`from + (to-from)*transform(f)`),
  `cubic_ease_interpolator.cpp`/`cubic_interpolator_solver.cpp`,
  `elastic_interpolator.cpp`/`elastic_ease.cpp`/`easing.hpp`
  (easeIn=0, easeOut=1, easeInOut=2).

## Limits (named)

- Only `CubicEaseInterpolator` and `ElasticInterpolator` decode;
  `CubicValueInterpolator`, springs and any future interpolator kinds
  refuse loudly at import.
- Eval tor takes `ms: u64` at the pub boundary (same as tracker path);
  fractional boundaries live inside the evaluator's f64 math.
- Non-`Node.x` animated properties (vertex/path/color/asset tracks)
  are the larger remaining census bucket — next breadth candidate.
- `.kz` companion requires the module basename to match; `--track`
  prints a stderr note when writing it.

## World Model

Signals: census4.jsonl eased-interpolator counts (36 files), oracle
sample diffs (max 1.2e-5 across 1,080 eased+linear samples), source
cross-checks of every ported formula against rive-cpp. The elastic
overshoot sample (1.0015 > 1.0 mid-segment) confirmed the curve —
not the linear fallback — was executing.

## Membrane

Action: none — the watermark frag from leg 1 already covers the
headless-oracle trap this leg reused; no new durable belief earned.
