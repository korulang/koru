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

# LEG 5 — non-interpolated keyframe kinds (arbiter t1qh, same worktree)

## Census (demand)

777 keyframe instances corpus-wide across the five remaining kinds:

| kind | instances | shape |
|---|---|---|
| KeyFrameId | 465 | enum/object references, hold semantics |
| KeyFrameUint | 105 | mostly discrete; a subset interpolates via roundToUint |
| KeyFrameBool | 89 | hold semantics |
| KeyFrameString | 80 | hold semantics, first-appearance table |
| KeyFrameCallback | 38 | fire reporting, not a value |

`tracks()` now parses all five kinds' frame layouts, resolves each
prop's kind per KeyedProperty (prop 606 `intrinsically-sized`
accepts `KeyFrameBool` or `KeyFrameUint` tags but rejects mixed
kinds on one prop), and `generate_tracks` emits per-kind evaluators
or fire-report tors.

## What landed

- `import_riv.py` — `DISCRETE_FIELDS` (31 type→prop entries) and
  `CALLBACK_FIELDS` (5 entries) verified against the generated
  `*_Base` accessor names; `INTERP_UINT_KEYS` routes the
  interpolating uint props through `eval_body(uint=True)` plus
  `__uround`/`__uint-seg-*`/`__uintmix` `.kz` procs replicating
  `keyframe_uint.cpp`'s f32 `roundToUint` path; `BOOL_BACKED_UINT`
  (606) collapses nonzero to 1/0 the way `setUint`/`getUint` do;
  strings encode as first-appearance table indices; discrete
  bool/id/uint/string emit step evaluators that ignore base/mix;
  callback props emit `*-fires`/`*-deltas` tors from
  `_fires_partition`/`_fires_leaf`, a port of
  `KeyedProperty::closestFrameIndex` + `reportKeyedCallbacks`'
  `isAtStartFrame`/`exactOffset` index math.
  `animation_start_ms` supplies `startTime(direction)` for the
  start-frame equality split.
- `observe_discrete.cpp` — typed getters/setters per prop family;
  id bases cover the full u32 range (Solo active-component ids hit
  4294967295); per-kind oracle reads.
- `observe_callbacks.cpp` — a `KeyedCallbackReporter` filtered on
  `(objectId, propertyKey)`. Reports carry the stored objectId
  verbatim, so no `Core*` resolve is needed — nested artboard
  bodies stay undecoded without an instance (`m_Objects` is empty
  until `apply()`), which is exactly the ball_test case.
- `check.py` — `DISCRETE_CASES` (11 assets) and `CALLBACK_CASES`
  (4 assets); kind-aware blend bases; fire counts compare exactly,
  deltas at 0.02 (f32 oracle seconds vs f64 model ms).

## Oracle results

- `check_discrete` — **380 samples across 11 assets, max error
  0.00000000**.
- `check_callbacks` — **374 samples across 4 assets, max error
  0.00333333** (f32 noise inside the 0.02 delta bound; fire counts
  integer-exact).
- Full `check.py` green — 4,920 track + 380 discrete + 374
  callback samples plus all router/reversal/motion cases.

Two harness bugs surfaced and were fixed before green: the observer
first tried `board->resolve(objectId)` which returns null on
undecoded nested artboard bodies (fixed by matching the raw
reported objectId instead), and `check.py` fed milliseconds to a
seconds-protocol observer (fixed with `/1000.0`).

## Coverage — imports vs exclusions

| kind | corpus instances | imported (type,prop) pairs | oracle-verified |
|---|---|---|---|
| KeyFrameId | 465 | Solo 296, DrawRules 121, CustomPropertyEnum 872, TextStylePaint 279, TextValueRun 272 | collapse_data_binds, bullet_man, component_based_conditions, text_style_keyed_font |
| KeyFrameUint | 105 | LayoutComponentStyle 596/598/599/604/606/632/655/656, Shape 450, Text 1027/1028, GridItemPlacement 1049/1050 | collapse_data_binds, additive_blendmode_test, text_vertical_trim_test |
| KeyFrameBool | 89 | ClippingShape 94, CustomPropertyBoolean 245, FollowPathConstraint 364, LayoutComponent 196, NestedArtboard(+Layout) 895, NestedBool 238, NestedSimpleAnimation 201, ScrollConstraint 891, ViewModelInstanceBoolean 593 | death_knight, animated_clipping, data_converter_to_number, follow_path_shapes |
| KeyFrameString | 80 | CustomPropertyString 246, TextValueRun 268 | component_based_conditions, data_bind_test_cmdq |
| KeyFrameCallback | 38 | AudioEvent 395, CustomPropertyTrigger 869, Event 395, NestedTrigger 401, ViewModelInstanceTrigger 1016 | ball_test, sound, stateful_keyed_trigger, custom_property_trigger |

Still excluded: `DataBindContext` objects interleaved in
keyframe streams failed `tracks()` loudly
(data_bind_keyframes_test slot 6) — resolved in LEG 6. The
"~516 uncovered pairs" figure first reported here was a census
artifact (slot→type map built from the wrong artboard span);
the corrected census in LEG 6 shows zero uncovered pairs.

## Limits (named)

- Callback tors model forward playthrough only
  (speedDirection 1, fromPong false); loop and ping-pong wrap
  reporting in `LinearAnimation::advance` is unmodeled.
- Uint interpolation covers only `INTERP_UINT_KEYS`; other uint
  props hold.
- The uncovered (type,prop) pairs above are skipped silently by
  `tracks()`, same as pre-leg-5 behavior for unknown props — they
  are named here, not loud.

## World Model

Signals: keyframe-kind census (777 non-interpolated instances),
`closestFrameIndex`/`reportKeyedCallbacks` index math ported to a
partition tree, oracle diffs (0.0 discrete, 3.3e-3 callback deltas
in ms). New signal: two observer-side traps — deferred artboard
bodies keep `m_Objects` empty until `apply()`, and protocol unit
mismatches (ms vs s) masquerade as semantic divergence.

## Membrane

Action: none — the deferred-decode and unit-convention traps are
harness knowledge, already encoded in the observer comments.

# LEG 6 — long-tail census correction + DataBindContext (arbiter t1qh)

## Census correction

The leg-5 "~516 uncovered instances" figure was wrong. The census
built its slot→type map from the last artboard span only while
scanning every `LinearAnimation` in the file, so target types were
misattributed across spans. Re-run with per-span maps: **all 777
non-interpolated keyframe instances sit on table-covered
(type,prop) pairs — zero uncovered.** The prop-296 "bindings
across ~12 component types" were all `Solo::activeComponentId`
(SoloBase prop 296, the only type carrying it); string/246 hits
were `CustomPropertyString`, bool/238+752 were `NestedBool` and
`Feather` — every one already imported.

## DataBindContext — decodable, semantics verified

`DataBindContext` (typeKey 447) is per-keyframe viewmodel binding
metadata: it follows each `KeyFrame*` object inside a
`KeyedProperty` run and carries `sourcePathIds` bytes (prop 588).
13 instances across 4 corpus assets
(data_bind_keyframes_test, data_bound_keyframe_test,
joystick_databound_keyframe_test, state_return_reuse) — the only
non-keyframe object type that interrupts a keyframe stream.

`tracks()` now skips it. The open question was whether a bound
keyframe's authored value or the viewmodel value wins under
`apply()`. Oracle probe on data_bind_keyframes_test: the observer
reads the **authored** keyframe strings/values — viewmodel
binding is a separate runtime layer that `LinearAnimation::apply`
does not resolve. So skipping the metadata and keeping authored
fallback semantics matches live rive-cpp exactly.

## Oracle coverage completed

Every remaining table pair got a case. DISCRETE_CASES grew 11→20
assets (850 samples, max error 0.00000000): GridItemPlacement
1049/1050 (layout_grid_stack), LayoutComponentStyle
598/599/604/606/632/655/656 across layer_writes, superbowl,
layoutstest_8-planets-grid, rewards_demo — including prop 606 in
both its KeyFrameBool and KeyFrameUint spellings — NestedArtboard
895 (bidirectional_binding_source), NestedArtboardLayout 895
(paused_nested_artboard_opacity), NestedBool 238, Feather 752,
TextValueRun 272, ViewModelInstanceBoolean 593
(component_stateful_vm_instance_2), and TextValueRun 268 through
interleaved DataBindContext. TRACK_CASES gained the same asset's
KeyFrameDouble x and KeyFrameColor tracks (5,120 samples total,
max error 0.00006142). CALLBACK_CASES gained NestedTrigger 401
(hunter_x_demo — 424 samples, max error 0.00333333).

One oracle-side blocker named honestly: ScrollConstraint 891
(inventory_demo_test_v2, the only corpus carrier) cannot be
oracle-verified — live rive-cpp asserts `(!m_content)` in
`FileAssetImporter::onFileAssetContents` during `File::import` on
that file's embedded `FileAssetContents`. The prop stays
table-covered with identical bool semantics; the blocker is in
the oracle's import path, not the track model.

`check.py` also grew `replay_samples`: Zig's comptime branch quota
caps one caller near ~500 chained handlers, and the case tables
crossed it — calls now chunk at 150 per caller and rows
interleave back into (time, call) order.

## Coverage — final state

| kind | instances | pairs imported | oracle-verified pairs |
|---|---|---|---|
| KeyFrameDouble | ~28.7K | TARGET_FIELDS + interpolator paths | all exercised families (24 assets) |
| KeyFrameColor | 1,718 | SolidColor/GradientStop/CustomPropColor/VMColor | all four (23+ assets) |
| KeyFrameId | 465 | 5 pairs | all 5 |
| KeyFrameUint | 105 | 14 pairs | all 14 |
| KeyFrameBool | 89 | 11 pairs | 10 of 11 (ScrollConstraint 891 oracle-blocked) |
| KeyFrameString | 80 | 2 pairs | both |
| KeyFrameCallback | 38 | 5 pairs | all 5 |

## World Model

Signals: corrected census (0 uncovered pairs — measurement error
caught by re-deriving types per artboard span), DataBindContext =
binding metadata not value, authored-vs-bound semantics resolved
empirically, comptime branch quota as a hard ceiling on chained
handler callers.

## Membrane

Action: none — the census bug was a probe artifact, corrected in
place; no durable belief changed.

# LEG 7 — VM/state-machine-adjacent keyframe pairs (arbiter t1qh)

## Census (demand)

With all seven keyframe kinds exhausted, the remaining temporal
surface was (type, prop) pairs outside every table — the
VM-instance/state-machine-adjacent tail. A full-corpus walk of
keyed streams produced ~30 uncovered pairs, every one resolving
`MISSING: []` against `allprops` (the wanted prop exists on the
type): Artboard 7/8, ArtboardComponentListOverride 859/860,
ComponentOrigin 1040, CustomPropertyNumber+ScriptInputNumber 243,
DashPath 690, Ellipse/Rectangle/Triangle 20/21 (+127 Star inner
radius), Fill/Stroke 712, GridTrack 1063, the four constraint
kinds 172, LayoutComponentStyle 498/499/508/512-517,
ListFollowPathConstraint 363/888/889, NestedSimpleAnimation
199/200, ScrollConstraint 762/763, Shape 9, Text 371,
TextModifierGroup 322/323/330/331, TextModifierRange
317/319/327, TextStyleAxis 288, TextStylePaint 274/370/390,
ViewModelInstanceNumber 575.

## What landed

- `import_riv.py` TARGET_FIELDS grew ~40 entries, accessors
  verified against generated `*_base.hpp` headers: parametric
  shapes route 20/21 to `width`/`height` (Prop 20/21 on
  ParametricPathBase), constraints share `ConstraintBase::
  strength` (172), text styles share `TextStyleBase::
  fontSize/lineHeight/letterSpacing`, CustomPropertyNumber/
  ScriptInputNumber/ViewModelInstanceNumber share
  `propertyValue`, NestedSimpleAnimation adds `speed`/`mix`
  beside NestedLinearAnimation's, LayoutComponentStyle gains
  gap/margin/padding/positionRight, ScrollConstraint gains
  `scrollPercentY`/`scrollIndex`, Shape 9 routes to NodeBase
  x/y (xArtboard/yArtboard share the stored field with 13/14
  per core_registry), Artboard 7/8 merges width/height into
  NODE_FIELDS, TextModifierGroup/Range get x/y/scale/falloff/
  offset/modifyFrom, GridTrack 1063 `trackValue`, DashPath 690
  `offset`, TextStyleAxis 288 `axisValue`,
  ArtboardComponentListOverride 859/860 `instanceWidth`/
  `instanceHeight`, ListFollowPathConstraint 363/888/889
  distance family, ComponentOrigin 1040 `originX`.
- `tracks()`/`animation_start_ms()`/`generate_tracks()` accept
  int board/animation selectors: three corpus files carry two
  artboards both named 'Artboard' with keyed content only in
  index 0 — `File::artboardAt(i)`/`Artboard::animation(i)`
  disambiguate; emitted prefixes become `artboard-N`/
  `animation-N`.
- `observe_tracks.cpp`/`observe_discrete.cpp` dispatch all new
  prop keys through the declaring generated bases, and both
  observers now apply **only the KeyedObject driving the
  queried slot** (`LinearAnimation::getObject`/`numKeyedObjects`
  → `KeyedObject::apply`) instead of `LinearAnimation::apply`.
  Whole-animation apply writes every keyed object — sibling
  LayoutComponentStyle keys route setters into yoga
  (`markLayoutNodeDirty` → `applyBaseStyle` on an
  uninitialized `YGStyle`) and segfault headless import,
  poisoning unrelated queries on the same animation.
  Scoped apply is semantically identical for the target
  (KeyedObject::apply resolves its own objectId) and fixed a
  latent crash that binary layout made flaky — HEAD survived
  computed_root_transform only because the garbage yoga
  pointers happened benign.

## Oracle results

`check.py` fully green: **7,040 track samples across 45 assets
+ one byte edit, max error 0.00006144** (f32 storage scale, same
ceiling as leg 3); 850 discrete / 21 assets at 0.0; 424 callback
/ 5 assets at 0.0033; all router schedules, 100 partitions,
asset edits and reversal/motion cases pass. TRACK_CASES grew
24→45 assets covering every census family above.

## Named oracle blockers (coverage table, not silent gaps)

- **LayoutComponentStyle 499 gapVertical**
  (computed_root_transform 'Timeline 1' slot 14): the setter's
  `gapVerticalChanged → markLayoutNodeDirty` chain reaches
  `LayoutComponent::applyBaseStyle` on a yoga style headless
  `File::import` never builds — SIGSEGV inside rive-cpp,
  deterministic for this object. Stays table-covered (scalar
  path identical to verified siblings 498/508/512-517, which
  oracle-verify clean on their own parent chains).
- **Fill/Stroke prop 712** (echo_show_demo 'Drop_Blur 2'/
  'Drop 2' + 'Thunderbolt 2/4'): KeyFrameDouble on a property
  key this rive-cpp does not implement — `CoreRegistry::
  setDouble` has no case 712, so live apply() is a silent
  no-op. Correct behavior is loud exclusion, which `tracks()`
  already does; there is no observable semantics to import.
- **ScrollConstraint 891** (leg 6 holdout, unchanged):
  FileAssetImporter assert on embedded contents.

## Coverage — final state

| surface | corpus demand | imported | oracle-verified |
|---|---|---|---|
| KeyFrameDouble scalar | ~28.7K instances | all table pairs | 45 assets / 7,040 samples |
| KeyFrameColor | 1,718 | 4-channel ARGB | all pairs |
| KeyFrameId/Uint/Bool/String/Callback | ~777 | per-kind apply semantics | 21+5 assets |
| VM/state-machine-adjacent pairs | ~30 pairs / ~40 props | all resolvable pairs | all but the 3 named blockers |
| prop 712 Fill/Stroke | 15 keyed objects | n/a — dead key in rive-cpp | n/a (no-op oracle) |

The (type, prop) keyframe census is now exhaustive: every
corpus keyed pair either imports and oracle-verifies, or is
named above with its blocker class.

## World Model

Signals: whole-animation `apply()` is not side-effect-free —
keyed objects are independent write scopes and sibling setters
can need runtime context (yoga layout, file assets) that
headless import lacks; scoped `KeyedObject::apply` is the
correct oracle granularity. Dead property keys (712) are a
real corpus phenomenon — newer-format files carry keys the
runtime silently ignores; loud exclusion beats importing
unobservable semantics. Duplicate artboard names are real —
index-addressed selection (`artboardAt`) is required, name
lookup silently picks the first.

## Membrane

Action: none — probe-level findings recorded in the report;
no durable belief changed.
