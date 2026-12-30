# Temporal programming in Koru

Working plan · 30 December 2026 · Koru main `29772833c` with local edits

## Running examples

The [startup sequence](../tests/regression/600_STDLIB/685_TEMPORAL/685_021_actions_only/input.k)
uses just `ms` and `actions`. Call `startup-run()` to execute the column in order
without a clock. For timed delivery, call `startup-enter()` once per activation,
then `startup-advance(prev, curr)` for each forward interval. Both routes pass
the authored time to `connect`. A jump from 49 to 51 passes 50.
Actions that produce outcomes need a wrapper Tor that handles them.

The [headless replay](../tests/regression/600_STDLIB/685_TEMPORAL/685_020_hsm_tracker_reaction/input.kz)
uses the experimental phase runner from 492_001. Entry at 16 ms starts
the local clock. Changing the input at 66 ms changes the sample from 4 to 2.
The machine stays in `mid` at 112 ms. At 117 ms the 100 ms marker writes
through a store watch before the child and parent decide. Reading the previous
frame's flag delays completion to 118 ms and fails the [trace](../tests/regression/600_STDLIB/685_TEMPORAL/685_020_hsm_tracker_reaction/expected.txt).
This example has one activation. Per-entity lifetimes have a separate
[store replay](../tests/regression/600_STDLIB/685_TEMPORAL/685_010_burning_instance_custody/input.k).

## Original plan

**Sample one reactive ramp.** A caller supplies a position
and a live target. At the midpoint, changing the target must change
the result even when time stands still. Start here because the result can be
checked with pencil and paper, in emitted code and eventually in a store
watch. No renderer, scheduler or playback object is needed for this proof.

## First implementation session

1. Start a failing regression under [685_TEMPORAL](../tests/regression/600_STDLIB/685_TEMPORAL/).
   Use a Koru caller, a runtime target and a fixed 50 ms segment. Record the
   actual failure. Use the scalar Tor style of [signal](../koru_std/signal.kz)
   and the trace assertions in [685_001](../tests/regression/600_STDLIB/685_TEMPORAL/685_001_exact_clock_and_bucket/post.sh).
2. Normalize elapsed nanoseconds to progress `p` in [0, 1]. For this test
   the origin is zero and duration is positive. Apply either identity or
   quadratic ease-in, then interpolate from zero to the target. Keep curve
   evaluation pure. The caller chooses the time. A curve must be reusable
   without reading a clock, acquiring filter history or mutating a store.
3. Run the following rows **in order**. The harness displays milliseconds
   and passes nanoseconds. Each output column is a separate sampling of
   the same inputs.

| Position (ms) | Peak | Linear | Quadratic |
| ---: | ---: | ---: | ---: |
| 0 | 8 | 0 | 0 |
| 25 | 8 | 4 | 2 |
| 25 | 4 | 2 | 1 |
| 50 | 8 | 8 | 8 |
| 75 | 8 | 8 | 8 |
| 12.5 | 8 | 2 | 0.5 |

The repeated timestamp catches a cache keyed only by time. The last row
catches a hidden forward-only playhead. For interruption, reverse the
linear ramp at 25 ms with peak 8. The return segment starts at 4 and
reaches 2 halfway back to zero. Clamp the input progress only. Also try
a curve with a weight above 1 and an elastic curve with a negative
weight. Preserve both outputs.

4. Compare optimized code for the same **runtime** position and peak with
   the equivalent handwritten arithmetic. Record target, mode, generated
   calls, storage and allocations. A literal-only example can fold to a
   constant and conceal the cost paid by a live caller.
5. Resolve `temporal-easing` using that example. Try named scalar verbs in
   a library first. Keep [signal smoothing](../koru_std/signal.kz#L79)
   stateful where a previous sample matters. Decide module placement
   separately from the arithmetic. Stop before introducing tracker grammar
   or a compiler contract. If blocked, keep the smallest failing example.

## Implementation order

Each row has an observable result. Move on when the preceding result can be
reproduced. Each decision below has an entry in the [source TODOs](../todo/todo.temporal.k).

| Order | Deliverable | Proof |
| --- | --- | --- |
| 1. `temporal-easing` | Named easing and scalar sampling | Pass the table above, including the changed target and backward seek. |
| 2. `temporal-proto-tracks` | One Proto-backed track, then a sparse tracker view | Sample the Character example below. At 200 ms, linear opacity is 4/7 even though its cell is empty. Reject an unknown field and a linear Boolean at the offending cell. |
| 3. `temporal-marker-delivery` | A separate operation for crossing markers | Compare one advance with split advances, a repeated boundary and a seek. Preserve the authored order of simultaneous actions. |
| 4. `temporal-instance-custody` | A Burning state driving a damage field | Reproduce two threshold crossings below. Interleave two entities and reuse a removed slot. No stale action may reach the replacement. |
| 5. `temporal-fused-reactions` | Compile the same behavior into a store stripe | Match the serial trace before measuring. Include a listener that changes the next guard. Inspect emitted code before proposing parallel scheduling. |
| 6. `temporal-named-asset-exports` | Import and compose named declarations | Reproduce the same trace from tracker source and mapped external data. Run the Rive machine headlessly before composing a renderer. |

## Related work that can proceed independently

**Scalar API.** Keep exact rate arithmetic while moving the prototype toward scalar inputs and named Tor outputs.
Exercise the existing sample and bucket regressions before retiring their
wrapper types. The current type-swap diagnostic depends on nominal wrappers.
Make an explicit decision about equivalent validation before changing that
test. Separately, try replacing the clock from the test side before Zig
emission. The existing replay substitutes the generated clock body.

**Local time.** Try `elapsed()` and `every()` after the clock substitution
test. Read a single site at 0, 9, 31 and 40 ms. Elapsed should return
0, 9, 31 and 40. With a 10 ms period and a first deadline at 10, the
number of newly due periods is 0, 0, 3 and 1. A deadline reset to
`now + period` at 31 would miss 40. Decide whether callers need that
count or just a Boolean. Neither verb needs a background thread.

**Compiler camera.** A camera could later let a reader follow a track from
its source through a generated store write. The [camera prototype](../koru_std/camera.kz)
can already inspect a transform at a source address. Shared locations
limit attribution. Neither a camera protocol nor an Omni UI is required
for timeline evaluation. Keep Rive as an integration check and leave
format-specific behavior in its importer.

A useful follow-up for the camera is to select one call in
[685_002](../tests/regression/600_STDLIB/685_TEMPORAL/685_002_delta_sites/input.kz)
and compare the same selection before and after elaboration. Today the
camera runs a transform on a copy. The [coordinator](../koru_std/compiler.kz#L865)
also runs earlier passes. Use [the stage dump example](../tests/regression/400_RUNTIME_FEATURES/430_COORDINATION/430_010_ast_dump_stages/input.k)
to check what the real pipeline saw. Keep observer selection separate
from module-authored findings and the CI policy that acts on them.
Do not let a viewing operation silently alter the target program.

## Baseline and design constraints

[Temporal](../koru_std/temporal.kz) already has two ways to work with time.

- `now()` reads the system clock and `delta()` returns elapsed nanoseconds.
  Each emitted site has one previous timestamp per thread. First visits
  and backward readings return zero. An entity that moves threads or
  shares a site with other entities needs its own origin or cursor.
- Explicit ticks, periods and phase carry support exact sampling. Keep
  one tick at 44,100 Hz exact. Rounding a period to whole nanoseconds
  before accumulation loses information. The bucket settles on requests.

Run the focused checks from the Koru root with an existing local compiler.

```sh
export KORU_STDLIB="$PWD/koru_std"
./run_regression.sh --no-rebuild 685_001 685_002 690_409
```

| Check | What it establishes |
| --- | --- |
| [685_001](../tests/regression/600_STDLIB/685_TEMPORAL/685_001_exact_clock_and_bucket/input.kz) | Absolute and incremental sample boundaries, rate changes and fixed-rate bucket decisions. |
| [685_002](../tests/regression/600_STDLIB/685_TEMPORAL/685_002_delta_sites/post.sh) | Independent histories in one pipeline, skipped visits and a second thread. |
| [690_409](../tests/regression/600_STDLIB/690_STORE/690_409_watch_grid_write/post.sh) | Each addressed cell changes before the next read. Capturing an ambient value through a grid index or write value must still fail with KORU161. |

All three regressions passed on this working tree with the existing compiler.
A byte-identical copy of `../koru-rive/probes/hsm/watch-grid.k` printed
`ready 1`. The [watch purity check](../koru_std/store.watch.kz#L142)
recognizes the generated grid widening wrapper and still scans its
operand. Preserve the two negative cases when changing that splice.

The goal is to let an imported module express temporal behavior as ordinary
Koru declarations. The author describes relationships. A consumer determines
which values, clocks, storage and code have to exist. Give a third-party
module the same route. Any missing compiler capability needs a small example
independent of a particular asset format.

## Working from the source

[The temporal TODOs](../todo/todo.temporal.k) join the repository manifest.
From the Koru root, run the following with the local compiler.

```sh
export KORU_STDLIB="$PWD/koru_std"
(cd todo && ../zig-out/bin/koruc todo.kz todo)
bash todo/selftest.sh
```

Look for names beginning with `temporal-`. The reader checks that each
`owed` entry names an existing test with an assertion. Running the test
establishes its result. A `doubted` entry asks for a decision and says
what can be dropped. After deciding, promote the work with a failing
regression under `tests/regression` or remove the rejected option. The
[existing sweep](../scripts/todo_sweep.sh) drives named witnesses.

Proposed names and tracker examples below are design sketches. No new
syntax, runtime or module boundary is settled by this document.

## 1. Measure time, frequency and rate together

Start with [monotonic time](../koru_std/time.kz),
[deadline pacing](../koru_std/time.waits.kz) and
[wall timestamps](../koru_std/clock.kz). Use the system clock directly for local observations. Supply scalar
positions to the arithmetic for device clocks, simulation and replay.

| Concept | Contract to exercise |
| --- | --- |
| Instant, duration, interval | Subtract instants within one clock domain. Add a duration to an instant. Define endpoints explicitly. |
| Deadline and period | Derive boundaries from the scheduled origin. Decide whether a late consumer skips, catches up or reports misses. |
| Frequency and phase | Cycles per second times elapsed seconds gives cycles for constant frequency. Keep accumulated turns separately from wrapped phase when counting crossings. |
| Rate | Preserve the numerator. Samples, beats, frames and tokens have different meanings even when all rates share a time denominator. |
| Transport | Map local positions to a clock. Changing tempo, pausing, reversing or seeking must have explicit effects on position and event delivery. |

[Quantity](../koru_std/quantity.kz) already knows Hz as inverse seconds.
Its [static dimension check](../koru_std/quantity.dims.kz) applies to a
limited set of literal expressions. Explore using those laws and Proto
affinities for typed declarations, with scalar or rational arithmetic in
hot loops. [Signal](../koru_std/signal.kz) already separates sample rate
from filter cutoff and resolves some fixed coefficients at compile time.
Keep filter-specific restrictions with the filter.

**First witness A — a lazy token bucket.** Start full at three tokens,
refill two per second and charge one per admitted request. Process rows
in order. A denial spends nothing. Preserve the fractional balance.

| Arrival in ms | Decision | Balance after decision |
| ---: | --- | ---: |
| 0 | admit | 2 |
| 0 | admit | 1 |
| 0 | admit | 0 |
| 0 | deny, retry at 500 | 0 |
| 250 | deny, retry at 500 | 0.5 |
| 500 | admit | 0 |
| 10500 | admit | 2 |

Compare a clock-driven reference with a request-only implementation.
Compute refill before charging and cap it at capacity. Serialize competing
requests on the same bucket. Two requests for the last token admit exactly
one. Next vary the rate halfway through an idle interval. Account for both
segments. Add a listener owed at the refill threshold with no arriving
request. That observer forces a wake-up or equivalent delivery mechanism.
A signal modulating cost or rate needs an explicit sampling or integration rule.

**First witness B — a multirate transport.** At 48,000 samples/s, a 120 Hz
simulation step spans 400 samples, a 60 Hz frame spans 800 and one beat at
120 BPM spans 24,000. At 44,100 samples/s and 120 Hz, taking the floor of
each absolute boundary gives spans of 367, 368, 367, 368. Rounding every
step to 368 gains 60 samples per second. Require exactly 44,100 after 120
steps, identical marker indices across different block sizes, and no phase
reset after a rate change unless requested. Check invalid rates, overflow,
zero elapsed time and the distinction between a stopped transport and an
undefined reciprocal.

## 2. Give a Proto temporal semantics

[Proto](../koru_std/proto.kz) supplies named identity and typed fields.
[Store](../koru_std/store.new.kz) expands compound members into paths and
[list](../koru_std/list.protos.kz) derives element fields.
[Grid](../koru_std/grid.new.kz) currently asks for seeded columns. A Proto
alone does not supply their initial values.

Sketch a timeline against a subset of a Character's fields. Keep time
vertical so adding a moment is a line edit. The final column names ordinary
flow calls. This illustrates the desired source projection only.

```text
entrance on Character
ms     x        opacity    visible    action
  0   -100      0.0        true       begin
200     10      .          .          .
350      0      1.0        .          settled
800      .      .          false      .
```

A dot means no key here. Opacity may be interpolating through 200 ms.
An empty action cell does nothing. Continuous and discrete fields need
different rules. Keep easing per segment and track. Validate each path,
nominal type, refinement and interpolation choice at its cell. Preserve
the distinction between an unkeyed field and writing a default. Explore
implicit row ordinals, patterns, repetition, offsets and nested timelines.

Make easing a named, composable transformation of progress. Test a reversal
by sampling the incoming transition from the outgoing value at interruption.
Clamping elapsed phase must still allow a curve to overshoot. Keep the
history of a spring or filter explicit. A stateful signal may require
replay or checkpoints for a seek.

Separate three ways of consuming one declaration.

* **Sample.** At 25 ms on a linear 0 to peak ramp lasting 50 ms, changing
  peak from 8 to 4 yields 4 then 2 at the same position. No playhead needed.
* **Traverse.** Propose forward delivery over (previous, current]. Advancing
  0 to 110 crosses markers at 50 and 100 exactly once in order. Splitting at
  50 with an extra zero step must give the same trace. A seek can sample
  without executing arbitrary code.
* **Activate.** Start from a flow, state entry or signal edge. Compare
  restart, independent spawn, resume, reverse and following external phase.
  Test cancellation inside a marker and exactly one settlement of each
  obligation. A static sequence may lower directly to timed continuations.

## 3. Compose stores, HSMs and signals

Use a burning entity as the first integrated trace. Entering Burning starts
a damage track for that entity. A store reaction fires at
`previous < 70 and current >= 70`. Replay 60, 75, 80, 65, 70, 70 and expect
two crossings. Interleave another entity, remove a row during playback and
reuse its slot. Check identity, active offsets, callbacks and cancellation.
A store watch can trigger a machine that changes the next guard immediately.

Share declarations and retain history per execution. Compare embedded state,
a shared clock with per-row origins, sparse active membership and independent
owned voices. A crossfade needs both histories while it lasts. Exercise
hierarchy, concurrent regions, trigger consumption per layer and interruption.
Keep the [parallel-phase replay](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/input.kz)
and [HSM design discussion](hsm-value-analysis.md) alongside the same-advance
router case. One decision per tick cannot reproduce every reactive cascade.
Specify a diagnostic for cycles that never settle.

### Two distinct directions to verify

Run these before connecting marker delivery to a store watch. They do
not block scalar sampling. The grid-write test above does not exercise
either direction.

* **Effect to store.** [690_332](../tests/regression/600_STDLIB/690_STORE/690_332_store_write_inside_custom_effect_arm/input.kz)
  previously failed with KORU161, unknown store acc. Restoring the missing tilde on
  the embedded store declaration in a temporary copy produced `sum 30`.
  Keep that assertion when repairing the parked test.
* **Store to effect.** [685_014](../tests/regression/600_STDLIB/685_TEMPORAL/685_014_watch_effect_result_unused/input.k)
  calls an effect-only producer at 49 and 50. Expect `marker 50` then `after`.
  The [emitter](../src/visitor_emitter.zig) checks for terminal arms after
  moving effects into handlers. [685_013](../tests/regression/600_STDLIB/685_TEMPORAL/685_013_watch_result_consumed_terminal/input.k)
  checks that a terminal binding still receives its result.

## 4. Choose the cheapest equivalent execution

Trace dependencies through watches, guards, marker calls and borrows.
A declared write to one column may cause another write through a listener.
Compare serial execution with fused stripes and partitioned execution.
Use dynamic indices that sometimes alias. Preserve the order of observable
effects, including two actions at one instant. Independent clock rates
alone prove no independence. Start with [parallel dependency cases](../tests/regression/400_RUNTIME_FEATURES/400_256_parallel_immediate_read/input.k),
[adaptive kernels](../koru_std/kernel.kz) and [sweep order](../koru_std/grid.sweep.kz).

For a monotonic track with no other writers, test deriving the crossing
deadline directly. Healing invalidates that proof. Measure one row, a dense
stripe and 30 active rows among 10,000. Compare identical workloads with
handwritten scalar and kernel versions. Inspect emitted calls, allocations,
traversals, dispatch and code size separately from latency and throughput.
For audio, include worst block time and avoid allocation or blocking on the
real-time path. Expose the chosen schedule and reasons a dependency prevented
fusion or parallelism. Treat zero overhead as a target to demonstrate.

## 5. Let other tools author the same program

Map JSON or spreadsheet columns explicitly to time, units, typed paths and
actions. Recover patterns, order, tempo and automation from a tracker such
as Renoise. Keep unsupported constructs visible. Allow generated declarations
to stay derived or materialize them as editable source. Test parse, print,
edit and reimport against the same trace. Omni and agents should be able
to address the same key in a tracker, curve editor and dependency view.

Use Rive as a demanding consumer. In the sibling checkout,
`probes/temporal/state_action_vm_sync.k` sketches file-scoped exports.
Both artboards name their machine State Machine 1. Qualify by artboard
and preserve authored names. Generate the store, HSM, timelines and visual
declarations independently. Compose the same behavior into a scene at
compile time. Inspect a headless build for retained renderer dependencies.

Replay `probes/hsm/check.py` schedules against generated behavior. At 16 ms
the entry action must reach done on the trigger advance. The timed machine
must still be mid after another 96 ms and reach done after 5 more. Compare
intermediate values during interruptions, draw twice without advancing,
then compare the composed scene against browser references. Headless
agreement alone cannot establish visual agreement.
