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

# LEG 3 — non-Node.x animated properties (arbiter t1qh, same worktree)

## Census (demand)

`probes/rive-temporal` census over the 608 corpus `.riv` files,
keyed by (target type, property key, keyframe kind). `KeyFrameDouble`
total: 28,662 instances. After leg 2's Node-transform coverage the
uncovered scalar demand was:

| family | keys | props |
|---|---|---|
| path vertices (Straight/CubicDetached/CubicMirrored/Asymmetric) | 5,589 | x 24, y 25, radius 26, cubic in/out rotation+distance 79-87 |
| RootBone transform+position | 2,946 | 15-18 shared, 89 length, 90/91 x/y |
| Bone transform+length | 1,261 | 15-18 shared, 89 length |
| TrimPath | 1,448 | start 114, end 115, offset 116 |
| Feather | 597 | strength 749, offsetX/Y 750/751 |
| gradients (Linear+Radial) | 485 | start/end x/y 33/34/35/42, opacity 46 |
| Stroke | 300 | thickness 47 |
| LayoutComponent extras | ~130 | width 7, height 8, fractionalWidth 706 |
| misc scalars | ~330 | Joystick x/y, NestedNumber value, FollowPath distance, NestedRemap mix/time |

`SolidColor` prop 37 `KeyFrameColor` (1,373) remains the single
largest uncovered bucket — a different value type (packed ARGB with
per-channel uint8 lerp+round), deferred to its own leg.
`KeyFrameId`/`Uint`/`Bool`/`String`/`Callback` (~970 combined) also
remain.

## What landed

- `import_riv.py` — `PROPERTIES` replaced by per-target-type
  `TARGET_FIELDS` maps verified against rive-cpp's generated
  `*_base.hpp` property keys: `NODE_FIELDS` (13-18, every Node
  descendant incl. Shape/Image/Text/Artboard), `BONE_FIELDS`
  (15-18 + 89 length — bones are `SkeletalComponent`, not Nodes;
  prop 13/14 unsupported on bones), `ROOT_FIELDS` (+90/91 x/y), and
  scalar tables for all vertex kinds, TrimPath, Feather, Stroke,
  Linear/RadialGradient, LayoutComponent, Joystick, NestedNumber,
  FollowPathConstraint, NestedRemapAnimation. `tracks()` returns
  `(columns, pfields)`; unsupported/duplicate props still refuse
  loudly (e.g. GradientStop prop 38 color, Feather prop 752).
- `observe_tracks.cpp` — rewritten as a per-property-key dispatch
  through the generated `*_Base` accessors (`as<VertexBase>()->x()`,
  `as<TrimPathBase>()->start()`, ...), the same accessors
  `CoreRegistry::getDouble/setDouble` routes `KeyFrameDouble::apply`
  through. `CoreRegistry` itself is an internal generated header
  (private includes) so the observer names the bases directly; all
  42 supported keys map 1:1 to declaring bases. Unknown key+type
  combos hit `as<>` asserts — loud, never silent.
- `check.py` — 16 new TRACK_CASES covering every new target family:
  StraightVertex (6-key x/y/radius), CubicDetachedVertex (9-14-key
  full cubic param set), CubicMirroredVertex, TrimPath (3-key
  start/end), Feather (5-key offsetX/Y + 4-key strength), Stroke,
  LinearGradient, RadialGradient (5-prop), LayoutComponent
  width+height, NestedNumber, FollowPathConstraint, NestedRemap
  time, Joystick (12-key x/y), RootBone x/y/scale/rotation/length,
  Bone scale/rotation, eased Shape target.

## Oracle results

- `python3 probes/rive-temporal/check.py` — **Headless comparison
  passed**: 3,000 property samples vs live rive-cpp across 19
  assets plus one byte-level asset edit, max error 0.00006142
  (up from 0.000012 — the new scalar props ride f32 object storage,
  so eval-vs-oracle deltas sit at f32 rounding scale; still 60x
  inside `reversal.LIMIT`). Router schedules, 100 timing
  partitions, asset-edit mutations and reversal motion cases all
  still green.

## Limits (named)

- `KeyFrameColor` (SolidColor/GradientStop/LayoutComponentStyle
  paint props, 1,373+ instances) is the top remaining bucket —
  needs 4-channel ARGB eval with per-channel uint8 `lround(clamp())`
  lerp semantics, not the scalar path.
- `KeyFrameId`/`Uint`/`Bool`/`String`/`Callback` (~970) unimplemented.
- `GradientStop` prop 39 (position) is mapped but has no oracle
  case — every corpus GradientStop animation pairs it with prop 38
  color, which refuses loudly first.
- Long tail of small scalar targets remains (~400 keys:
  LayoutComponentStyle, TextStyle*, constraints, shapes' geometry
  props) — each is now a one-line `TARGET_FIELDS` entry plus an
  observer key plus a TRACK_CASE.
- Mixed color+scalar selections (e.g. GradientStop {38,39}) reject
  loudly on the unsupported prop rather than partially importing.

## World Model

Signals: prop census histogram (28,662 KeyFrameDouble instances
classified by target type), oracle sample diffs (max 6.1e-5 across
3,000 samples / 19 assets), generated-base accessor table (42 keys
verified by compilation). The CoreRegistry dead-end is itself a
signal: generated registry headers are internal-only; the typed
base dispatch is the public seam.

## Membrane

Action: none — the per-leg pattern (census → typed map → oracle
case per family) is already the working doctrine; no new durable
belief earned.

# LEG 4 — KeyFrameColor tracks (arbiter t1qh, same worktree)

## Census (demand)

`KeyFrameColor` totals 1,718 instances corpus-wide, the largest
single uncovered keyframe kind after `KeyFrameDouble`:

| target | prop | key | instances |
|---|---|---|---|
| SolidColor | 37 colorValue | 1,373 |
| GradientStop | 38 colorValue | 314 |
| CustomPropertyColor | 836 propertyValue | 30 |
| ViewModelInstanceColor | 555 propertyValue | 1 |

All four props are packed ARGB ints (`0xAARRGGBB`, prop 88 of the
keyframe object carries `{'color': int}`). Wire keys differ from
`KeyFrameDouble`: `{67 frame, 68 interpolationType, 69
interpolatorId, 88 value}` — no prop 70.

## What landed

- `import_riv.py` — `COLOR_FIELDS` maps the four color props;
  `tracks()` merges them with `TARGET_FIELDS` into `prop_fields`
  and returns `"color"` as the field tag for color props (scalar
  fields keep their names). `KeyFrameColor` objects parse through
  the same frame/mode/interpolator path as doubles, validating the
  packed value is a uint32; `KeyFrameDouble` under a color prop (or
  vice versa) still refuses loudly. `GradientStop` prop 39
  (position, a `KeyFrameDouble`) joined `TARGET_FIELDS` — gradient
  stops animate position and color together.
- Emit: each color prop produces four channel evaluators
  (`color-r/g/b/a`, channel order r,g,b,a matching the observer).
  Keys unpack per channel at generation time; hold segments and
  exact-key hits return raw channel ints. Interpolated segments go
  through `__u8lerp` — a `.kz` proc replicating `colorLerp`'s
  per-channel `lround(clamp(a*(1-mix)+b*mix))` in f32. Eased color
  segments get combined `__u8lerp-cubic`/`__u8lerp-elastic` procs
  because Koru rejects calls nested inside argument position —
  the transform folds into the same call as the lerp. The outer
  animation-mix blend reuses `__u8lerp` on each channel, mirroring
  `applyColor`'s outer `colorLerp(current, trackResult, mix)`.
- `observe_tracks.cpp` — color keys (37/38/555/836) take a decimal
  packed-ARGB base token, reseed via typed `colorValue(int)` /
  `propertyValue(int)` setters, and print `r g b a` per sample.
  Scalar key 39 gained `GradientStopBase::position()` cases.
- `check.py` — list-valued prop specs mark color tracks; packed
  ARGB blend bases (0x11223344, 0x80A0B0C0, 0xFF00FF00, 0x33445566)
  exercise all four mixes; each observer line fans out to the four
  channel tors with per-channel base slices.

## Oracle results

- `python3 probes/rive-temporal/check.py` — **Headless comparison
  passed**: **4,920 property samples** vs live rive-cpp across 23
  assets plus one byte-level edit, max error 0.00006142 — identical
  to leg 3's ceiling, meaning color channels match exactly (uint8
  outputs contribute zero error; the residual is scalar f32
  storage). 13 new TRACK_CASES cover: cubic-eased SolidColor
  (7-key Moon_Loop, 11-key Thunderbolt, 3-key Thundering-Kids),
  cubic-eased GradientStop {38,39} pairs (AI Idle, AI_Loop,
  Sunset), all-hold mode-0 SolidColor (spotify Blink), mixed
  hold+interpolate (zombie Rot_1, rocket Press), linear-only
  (car_widgets RL_Red/FL_Red), and CustomPropertyColor
  (data_converter_to_number).

## Limits (named)

- `KeyFrameId` (586), `KeyFrameUint` (146), `KeyFrameBool` (113),
  `KeyFrameString` (81), `KeyFrameCallback` (39) remain — ~965
  instances, mostly enum/id bindings rather than interpolated
  values; `apply()` dispatch is shared but value semantics differ
  per kind (no lerp for id/string/bool).
- Color tracks under `LayoutComponentStyle` and other paint
  parents outside `COLOR_FIELDS` still refuse loudly.
- Eased color coverage is cubic-only in the corpus TRACK_CASES;
  the elastic channel proc is emitted but has no oracle case yet
  (no elastic KeyFrameColor found in sampled assets).

## World Model

Signals: keyframe-kind census (1,718 KeyFrameColor vs 28,662
KeyFrameDouble), packed-ARGB channel decomposition verified
channel-by-channel against `colorLerp`, oracle sample diffs (max
6.1e-5 across 4,920 samples / 23 assets — color channels exact).
New signal: Koru's no-nested-call rule shaped the emit — eased
channel interpolation required fused transform+lerp procs rather
than composition.

## Membrane

Action: none — same per-leg doctrine held; the fused-proc pattern
is a Koru-language constraint workaround, not a durable belief.
