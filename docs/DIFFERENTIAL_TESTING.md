# Differential testing across Koru variants and external runtimes

Design proposal, 2026-12-14. Example checked on `recwar/collapse-land` at
`1a2a24a64bbd385a69fdcc4c930fb0ab1b84dc8f` with Lean 4.25.0.

**Replay one experiment through independent implementations and compare what a
consumer can observe.** The reusable part is generating cases, controlling replay,
aligning observations, reducing failures and saving regressions. Each domain
defines what agreement means. A Koru contract gives us types and call sites.
It cannot tell us which timings, numeric errors or visual differences matter.

## Run a stateful comparison today

[Regression 8220](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8220_differential_variant_pair/input.k)
prints paired results. [Regression 8227](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8227_differential_variant_sweep/input.k)
checks Zig, Lean, LLVM and MLIR inside one executable.
[The latch example](../examples/differential/latch.k) extends that pattern to
history. Widths above 500 open a latch, widths below 500 close it, and exactly
500 preserves its previous state. Each implementation consumes its own prior
result. Feeding both the Zig state would hide errors in Lean's history.

From the repo root with a built compiler and the Lean variant toolchain installed,
run these commands in one shell. Use a fresh directory for each build so the
linker sees only this case's generated Lean files.

```sh
compiler="$PWD/zig-out/bin/koruc"
case_dir=$(mktemp -d)
cp examples/differential/latch.k "$case_dir/input.k"
(cd "$case_dir" && "$compiler" input.k && ./a.out)
```

The expected run covers all 81 four-step histories over 499, 500 and 501
from initial state zero. It makes 324 comparisons. This finite domain leaves
other widths, initial states and longer histories open.

## Compare compilation with execution

[Regression 220_061](../tests/regression/200_COMPILER_FEATURES/220_COMPILATION/220_061_retained_phase_observations/input.kz)
imports [one module](../tests/regression/200_COMPILER_FEATURES/220_COMPILATION/220_061_retained_phase_observations/phase.kz)
with two retained tors. The compiler calls `bake` while rewriting a flow
and records each exit by name and payload. The emitted program calls
`replay`. Both calls come from host code. Each phase rejects the presence
of the other handler. Run `./run_regression.sh 220_061_retained` to check both.

| Input | Expected exit | Payload |
| --- | --- | --- |
| 21 | computed | 43 |
| 1 | computed | 3 |
| 0 | refused | 3 |

The two tors declare their exits in opposite orders. The transform writes
a literal using the selected exit name in the runtime tor’s output type.
Comparing numeric tags would confuse the two exits. Comparing payloads
alone would miss a change from `refused 3` to `computed 3` at zero.

To check the comparison, change the refusal in either implementation to
`.computed = 3` in a scratch copy. Changing just one side should trigger
`phase discrepancy`. Changing both should trigger `shared wrong result`
because the expected exits are pinned independently.

The same split lets the Rive scene compiler bake cubic trim operations
while its runtime applies them to live paths. Both enter the geometry
code in `koru-rive/trim/index.kz`. Because the algorithm is shared, compare
its output to an independent browser reference as well.

## Check a proof alongside the run

[Regression 8227](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8227_differential_variant_sweep/post.sh)
checks a theorem on every scored run through the existing regression hook.
After the four implementations agree on 0 through 499, Lean checks the
emitted `koru_lean_compute` definition. For every `Int32` input, its signed
result equals mathematical doubling **if and only if** the input is between
−1,073,741,824 and 1,073,741,823 inclusive. The hook pins Lean 4.25.0 and the
reviewed axiom report so that an admitted proof fails the regression.

The hooks in 8227–8229 also apply the named theorems to explicit Lean
`example` statements. This matters even when the dependency report is
unchanged. Removing the final-position clause from `releaseOnceLast` left
its axiom list at `[propext]`. Replacing the pixel witness `tight` with a
proof of `True` still required no axioms. Both weakened proofs were accepted
by the old dependency checks and rejected by the typed examples. Review
changes to the expected proposition and its definitions as specification
changes.

To separate the checks, change only the Lean body in a scratch copy to
`if value == -1 then 0 else value * 2`. The sweep still passes. Evaluating
the altered function at −1 gives 0 instead of −2, a counterexample to the
theorem. A failed proof on its own could also mean the proof script needs
updating after a valid implementation change.

The executable Lean variant returns a value. Lean checks a theorem about
that function. Keep the two verdicts separate. Use the generated definition
directly so a handwritten copy cannot drift from the function linked into Koru.
This sidecar uses standard Lean on stdin and requires no new Koru syntax.

```sh
cat > "$case_dir/hold.txt" <<'LEAN'

theorem hold (prior : Int32) : koru_lean_latchWidth prior 500 = prior := by
  simp [koru_lean_latchWidth]
#print axioms hold
LEAN
cat "$case_dir/koru_lean_latchWidth.lean" "$case_dir/hold.txt" |
  lean +leanprover/lean4:v4.25.0 --stdin
```

The checker reports `[propext]`. The theorem covers every Lean `Int32` prior at
width 500. It says nothing about other widths, the Zig implementation, the ABI
or the correctness of code generation. Record the theorem, assumptions, axioms,
toolchain and definition hash with the run. Reject admitted proofs such as
`sorryAx`. A failed proof attempt alone does not establish a counterexample.

Try each change independently in a fresh copy of the example.

| Change | Proof of hold | First runtime disagreement |
|---|---|---|
| Original | Checks | None in the sweep |
| Lean changes `width < 500` to `width <= 500` | Leaves `0 = prior` unsolved | Code 5, tick 2, widths [501, 500], Zig 1, Lean 0 |
| Zig changes `width == 500` to `width < 500` | Still checks | Code 2, tick 2, widths [501, 499], Zig 1, Lean 0 |

Both bad histories need their first event. From state zero, replaying just the
second width misses the defect. Preserve the prefix when reporting a failure.

## Test the observer before comparing implementations

A Koru consumer supplies typed continuations. The producer can deliver an
effect several times before selecting a terminal. A consumer may filter the
deliveries, so a trace at one subscription describes what reached that
subscription. It does not necessarily describe every firing in the producer.

These checks run inside the Koru regression suite on `recwar/collapse-land`.

* [516](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/516_tap_preserves_effect_guard/input.kz)
  compares a filtered subscription with and without an item tap. The original
  observer erased the consumer's guard and widened [6] to [5, 6, 7]. An
  unfiltered tap now retains both the guard text and its parsed expression.
  The two terminal counts must still be 3. A separate question remains when
  both the tap and the subscription specify filters.
* [517](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/517_differential_continuation_history/input.kz)
  compares forward and reverse traversal through the same consumer tors.
  Both ways of visiting [5, 6, 7] produce sum 18 and count 3. The first
  observed `! each` differs, with 5 on the left and 7 on the right. A
  palindrome controls for false positives. The test checks for missing
  observations before accepting equality. Changing the reverse implementation
  to traverse forward should turn this regression red.
* [518](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/518_reduce_continuation_difference/input.kz)
  replays both producers from a Koru flow. The reducer fires
  `! probe []const i32 -> Observation`. The consumer answers with both
  histories. The reducer compares them after repeating the original input
  and the selected witness. A changed history takes the `| unstable` branch
  even if both sides agreed each time. The control returns 43 on both sides
  and then 44 on both sides. Calling this equal fails the regression.

For 518, take the seed [1, 5, 6, 7, 1]. Forward and reverse traversal first
disagree on 5 versus 7. Removing the 6 preserves this, but removing either
outer 1 changes the first mismatch. A greedy single-deletion search stops at
[1, 5, 7, 1]. The bounded search finds **[5, 7]** and replays it to confirm.
The occurrence index can move. The branch and ordered pair of values must
stay the same. This establishes a shortest order-preserving subsequence for
this deterministic predicate. The search is exponential and capped at 16
inputs. The result carries both the reduced input and the confirmed difference.

The second consumer of `minimize` replays a stateful threshold test. A width
above 500 arms the next delivery. While armed, each width of at least 500
fires two pulses. The mutant resets on equality. On [499, 501, 501, 500, 499]
both produce [501, -501], then the left emits [500, -500] after the right
has finished its deliveries. The shortest witness **[501, 500]** preserves
the first unmatched value, 500, and the side that ended early. A comparison
that stops at the shorter stream would have missed the defect.

Each side reports how many values it emitted. A disagreement between that
count and its own recorder invalidates the measurement. Removing the right
pulse observer should fail with `incomplete trace`. Changing the mutant back
to the reference condition should fail with `unexpected verdict`. These
controls exercise separate failure modes. An incorrect count in the producer
would also invalidate this measurement, so the test cannot attribute blame
from the count alone.

The observation is woven by [std/taps](../koru_std/taps.kz). The consumer
has no tracing argument. In 516–518 the author writes each tap by hand.

[519](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/519_derive_continuation_observers/input.kz)
derives the tap from the local `tor` declaration. The test declares
`~traceContract(baseline)` and `~traceContract(candidate)`. A test-local
transform builds one continuation per declared arm and passes the resulting
AST to the existing tap transform. Both consumers discard every delivery.

At input 1 the histories agree. At input 0 both sides deliver the numbers
0, 0 and finish with 2. The first difference is `[1] ! stop 0 vs ! start 0`.
Comparing the payloads alone would lose the control-flow difference.
Renaming the effects changes the recorded names automatically. Removing
either observer must fail with `incomplete observation`.

The transform supports named, non-resuming arms carrying one `i32` or
`usize`. It selects a recorder by payload type and preserves the branch
kind and name independently. In 519 the recorder keeps the signed deliveries
and terminal count in a tagged union. The test still assigns sides, checks
the expected length and terminal, and decides whether order matters.

The fixtures use sequential, fixed-capacity recording.
A general comparison needs independent per-call storage, explicit ordering
rules for parallel producers, and a completeness check for contracts that
do not report an emission count.

With sibling Koru and koru-libs checkouts, run all four cases from the Koru root
using a built compiler and the native runner (koru-libs `218d814` or later).

```sh
export PATH="$PWD/zig-out/bin:$PATH"
cases="$PWD/tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS"
(
  cd ../koru-libs || exit 1
  for name in 516_tap_preserves_effect_guard 517_differential_continuation_history 518_reduce_continuation_difference 519_derive_continuation_observers
  do
    koruc suite.k test --root "$cases/$name" --category discovered || exit 1
  done
)
```

Look for `1/1 passed` on each filtered run. An unscored case does not count
as a pass, even if the runner exits zero. The independent Bash entry point
is `./run_single_test.sh "$cases/$name"` for each directory.

## Check for mistakes shared by both sides

[335_063](../tests/regression/300_ADVANCED_FEATURES/335_OBLIGATION_STRESS/335_063_replay_effect_discharge/input.kz)
uses two continuations. One explicitly releases an obligation after the last
delivery. The other relies on compiler insertion. The default native run
derives an expected history from each count from 0 through 256. It checks
each side separately for acquisition, every delivered index in order, and
one release bearing the original count. Only three sample pairs go to stdout.

In a scratch copy, change the return in `acquire` to
`return if (n == 2) n + 1 else n;`. Both histories for 2 now read
`AI0I1R3`. The default run rejects them because the contract requires
`AI0I1R2`. `python3 scripts/differential.py run ./a.out '[0,1,2,3]'`
reports agreement. Replay deliberately exposes the raw pair so that a
one-sided error can still be reduced. Run both checks when evaluating a change.

### Compare separately built programs

Use `--against` when each program can already print one JSON value per input.
For example, two latch implementations can each return their own state after
each width. Neither program has to link the other or know how to compare results.

```sh
python3 scripts/differential.py run ./zig-latch '[499,501,500]' --against ./lean-latch
```

Both processes start fresh with the same `KORU_REPLAY` array on every trial.
A line containing `[501,1]` is one observation in this mode. If an independent
third implementation exists, add `--oracle ./model`. The reduced replay
command includes every participating executable.

The runner repeats the original history and the final reduced history from
reset. It compares the complete sequence of JSON values on each repeat,
including steps where all programs agree. If both programs return 1 in one
run and 2 in the next, the verdict is inconclusive (exit 3). Frame replay
can check only the differences returned by its image comparator.

[Regression 8228](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8228_obligation_oracle/input.kz)
runs one Koru implementation with inferred release against a separately
compiled Lean model. The post hook checks the proof dependencies and
compares the complete ordered trace for counts 0 through 256. From the
Koru root, with Python 3, Lean 4.25.0 and the compiler on hand, run

```sh
export PATH="$PWD/zig-out/bin:$PATH"
case_dir="$PWD/tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8228_obligation_oracle"
(cd ../koru-libs && koruc suite.k test --root "$case_dir" --category discovered)
(cd "$case_dir" && bash post.sh '[2]')
```

The second command reuses the scored Koru executable and rebuilds Lean.
Changing `acquire` to return 3 only when n is 2 gives `AI0I1R3` against
`AI0I1R2`. The reduced command in the report runs from the case directory.

### Run an independent model on the same history

The optional `--oracle` executable receives the same JSON array in
`KORU_REPLAY` as the paired executable. It prints one JSON value per input.
On each replay, including reduction trials, the runner starts both programs
fresh and compares all three observations. Each program owns its input
schema. A count, a record describing a clipped interval and a sequence
of controller actions all fit this protocol.

From the Koru root, with Lean 4.25.0 installed, run

```sh
compiler="$PWD/zig-out/bin/koruc"
work=$(mktemp -d)
cp tests/regression/300_ADVANCED_FEATURES/335_OBLIGATION_STRESS/335_063*/input.kz "$work/"
cp examples/differential/obligation.lean "$work/"
(cd "$work" && "$compiler" input.kz &&
  lean +leanprover/lean4:v4.25.0 -c model.c obligation.lean &&
  leanc +leanprover/lean4:v4.25.0 -o model model.c)
python3 scripts/differential.py run "$work/a.out" '[0,1,2,3]' --oracle "$work/model"
```

The [Lean model](../examples/differential/obligation.lean) proves that its
typed trace ends with exactly one release carrying the input count, for
every natural count. Its string encoder and Koru's emitted code are checked
by execution. With the shared mutation above, the reducer keeps only
`[2]` and reports `AI0I1R3` twice against `AI0I1R2`. Run
`KORUC=./zig-out/bin/koruc python3 scripts/test_differential.py -v` with Pillow
installed to check all 257 counts, the shared mutation, the theorem's axiom
report and replay of the reduced command.

### What does accepting a continuation guarantee?

[The finite-flow model](../examples/differential/obligation_flow.lean)
starts after resolving names and choosing a unique terminal disposer for
each binding. An issue adds a fresh binding ID, a borrow requires it to
be live, and a spend consumes it. A fork models two named exits after
resolution. Both arms inherit the same incoming obligations. A run takes
one arm at each fork.

Lean checks the following statements for arbitrary finite trees.

- `insertionExact` equates automatic checking with strict checking after
  inserting cleanup. An explicit double spend still fails.
- `acceptance` proves both directions between acceptance and safety on
  every path of the rewritten tree. The independent `Safe` relation has
  no step for using a dead binding and no terminal with outstanding debt.
- `preserves` proves that the chosen source actions remain in order.
  Cleanup appends exactly the outstanding IDs, newest first.
- `everyExit` counts issues and spends separately for each binding.
  It also proves safety, since equal counts alone permit spending first.
- `resumptions` composes an independently checked handler with a safe
  caller continuation. Any finite list of deliveries may take different
  paths. Each delivery starts with an empty local scope and must use
  fresh IDs for local acquisitions. The caller's outstanding bindings
  survive each delivery. This covers handlers that leave outer resources
  alone. It does not model borrowing an outer resource or escaping a handler.

Run from the Koru root with the built compiler, Zig, Python 3 and the
Lean 4.25.0 toolchain installed.

```sh
python3 scripts/check_obligation_flow.py
```

[The comparison](../scripts/check_obligation_flow.py) checks the theorem
statements and their reported axioms before reading Lean's decisions.
It puts zero, one or two explicit releases on each of two exits, with
automatic discharge enabled and disabled. It asks the actual compiler
twice per case, in ordinary code and under `~test` substitution. The
18 cases yield 36 decisions. A refusal needs a resource diagnostic.
On refused inputs the call always takes the left arm, so a broken right
arm alone must still cause a refusal. Accepted inputs execute both ways.
A separate run acquires 5 then 7. Releasing 5 explicitly on the left
gives 5 then 7. Leaving both to cleanup on the right gives 7 then 5.
Two `~test` cases force the opposite exit from the real choice and record
the arguments to the release mock. Both must match Lean's order for the
forced exit, even though either exit would pass a count-only check.

This proves properties of the Lean model. The comparison samples the
implementation. It does not prove that Koru resolves binding identities
correctly or that the emitted code implements every rewrite. Transfers,
shared joins, disposer selection and host implementations remain outside
the model. The next step is to compare the compiler's own resolved flows
before and after insertion with the ordered suffix in `preserves`.

### Check that the harness preserves the observation

[395_015](../tests/regression/300_ADVANCED_FEATURES/395_TESTING/395_015_test_auto_discharge/input.kz)
crosses two independent changes. Put the chain directly in a test or behind
a composed tor. Release the resource explicitly or let the compiler insert
the call. Each of the four paths must reach the mock once. Doubling the
mock counter must fail all four assertions. A test transform that emits the
module before automatic discharge can pass the direct cases and lose
cleanup inside the composed tor.

Now hold the payload constant at 5. The `granted` exit carries an obligation
and `denied` carries none. The ordinary program visits both exits. Each
mock selects the opposite exit to the one the real gate would take for
that input. Swapping the two exit tags in the generated code must fail
both tests. Doubling the release count must leave the denied test green.

The same fixture also [checks the compiler's decisions](../tests/regression/300_ADVANCED_FEATURES/395_TESTING/395_015_test_auto_discharge/check_obligations.py).
Run each direct chain twice, once as ordinary code and once inside the
test transform. Both must reach the expected decision. A compiler crash
cannot stand in for a refusal.

| Explicit releases | Automatic discharge enabled | Automatic discharge disabled |
|---|---|---|
| 0 | Accept | Refuse and name the missing release |
| 1 | Accept | Accept |
| 2 | Refuse use after discharge | Refuse use after discharge |

[115_053](../tests/regression/100_MODULE_SYSTEM/115_COMPTIME_MIRROR/115_053_testing_assert_in_module/input.k)
checks an important boundary. Adding an unrelated test in a caller must
leave the imported implementation's own cleanup pass intact. The caller
needs the signatures to check its flows. Rechecking an imported body too
early reported a leak in code that would have inserted the release. Only
that release prints the expected line.

The same distinction matters for visual comparisons. In koru-rive's
`reset_phase`, the browser frame exposed a horizontal offset and a separate
Yoga layout probe measured the width of the enclosing box. That measurement
distinguished a sizing error from an arbitrary translation that could have
made the pixels line up. For each experiment, identify one fact that can
be checked independently of the two implementations under comparison.

## Proposed shared runner

1. **Define the experiment.** Name the contract, implementations, input domain,
   preconditions, reset procedure, observation points and comparison rules.
   Start with explicit cases and boundary values. Add seeded sequences later.
   Specify overflow, NaN and error behavior before comparing numeric variants.
2. **Replay independently.** Give each participant the same immutable input
   transcript and its own state. Include time steps, input order, resources and
   random choices. An external adapter can drive a browser or native runtime.
   Isolate side effects. If a required source of randomness cannot be controlled,
   mark the affected comparison inconclusive.
3. **Align observations.** Match by case, logical tick, phase, stable object
   identity and occurrence. Compare branches, values and ordered events where
   observable. A missing expected event is a difference. A broken recorder is
   a measurement failure. Never silently truncate to the shorter trace.
4. **Evaluate and explain.** Return match, mismatch, inconclusive or harness
   error for each comparison. Keep proof status separate. Report both values,
   the rule and the earliest observed disagreement. Agreement can reflect a
   shared bug. A disagreement alone cannot name the faulty implementation.
5. **Reduce and replay.** Remove suffixes, events and scene components, then
   simplify values while preserving valid inputs and the same failure signature.
   Recheck from reset. Save a standalone case, replay command, versions, seed,
   comparison policy and evidence. Promote stable cases into the existing
   regression tree after deciding which behavior the contract requires.

A useful result should let a second agent reproduce a defect without reading
the original investigation. Measure time to reproduce, reduction in case size,
known defects detected and false alarms on repeated unchanged runs.

## Visual output exercises the same runner

For a Rive scene, compare Koru/Metal against a reference runtime at fixed
simulation ticks. For a game, replay controller events against two builds.
Pin viewport, pixel ratio, camera, fonts, assets, color space, alpha convention
and capture phase. Compare logical time even when wall-clock frame rates differ.

| Observation | Agreement rule | Useful evidence |
|---|---|---|
| State transition | Same selected branch and event order | First differing event and input prefix |
| Layout or transform | Coordinate-space-aware numeric tolerance | Object, property, units and delta |
| Draw operations | Equivalent visible effect where batching differs | Clip stack, paint, opacity and bounds |
| Frame | Explicit per-channel and spatial tolerances | Paired captures, mask, changed area and pixel values |
| Motion | Compare aligned frames and trajectories | First differing sample and last agreeing sample |

A Rive example shows why the distinction matters. At sampled tick 3 of
`transition_artboard_condition_test`, both renderers exposed 51 solid columns.
Canvas painted them red and Metal painted them gray. A motion score based on
pixel changes also moved. Inspect the color and the active child state before
changing the clock. Matching widths alone cannot identify the cause.

Keep the standalone render apart from continuous playback. If ticks 1 and 3
are sampled, a mismatch at 3 leaves tick 2 unknown. Replay more densely to
locate onset. If references disagree, retain both captures and report uncertainty.
When no reference exists, test a specified relation, for example that replaying
a deterministic scene after reset reproduces its frames. Such a check can
detect state leakage even when both renders share a drawing error.

### Check the input, clock and observation separately

Three controls from the sibling `koru-rive` checkout exercise different
ways a comparison can go wrong. The commands live in
`oracle/placement/README.md`. The first two were measured at `205aa51`.

* **Delivery.** For `reverse_state_freeze`, comparing two blank browser
  renders gave perfect agreement when the runner omitted the trigger from
  both inputs. Fire `show` after tick 1, omit it, then try a missing name.
  At tick 3 these must give alpha 34, alpha 0 and a failed measurement.
* **Clock.** On `reset_phase`, WebGL ran nine callbacks and still captured
  the first pose at tick 9. An untimed redraw left a 64.6-pixel vertical
  error against a C++ recorder. Redrawing at the simulated time kept all
  five Canvas captures byte-identical. Both browser backends then followed
  C++ within 0.6 pixels. A deliberately doubled advance must disagree.
* **Observation.** A red panel can fade while every straight RGB value
  stays fixed. Preserve alpha through readback. The frame comparator
  composites over black and white to expose opacity changes while
  ignoring hidden colors under full transparency. In Rive
  `b8a0116`, `oracle/placement/check_trigger.py` matched fresh Metal
  output to both browsers for all ten ticks at zero tolerance. Delaying
  the trigger one tick isolated tick 3 with 10,000 changed pixels. Tick 4
  retained identical red RGB and differed only in alpha, 68 versus 34.

A useful handoff includes the input transcript, the observation point, a
control that should change the verdict, and the smallest replay that still
reproduces it. On the compiler side the observation can be the selected
continuation or a diagnostic. On the rendering side it can be a draw
transform or a pixel. A control that fails to change the verdict is a
reason to investigate delivery or recording before changing either producer.

### What the two backgrounds guarantee

[The Lean model](../examples/differential/composite.lean) describes one
straight-alpha channel over an opaque background. For color `c`, alpha
`a` and background `b` in 0 through 255, round to the nearest byte with
`(c*a + (255-a)*b + 127) / 255` using integer division.

Lean proves that if both endpoint differences are at most `k`, then the
difference at every intermediate background is at most **`k + 1`**.
Before rounding, the difference is affine in the background, so one
endpoint bounds it in each direction. Independent rounding costs at most
one extra level. This applies separately to each channel at each pixel.

The extra level is necessary. With alpha 1 and red values 0 and 1, both
outputs agree over black and over white. Over gray 128 the red outputs are
127 and 128. A zero-tolerance frame match means equality on the two tested
backgrounds. It leaves that one-level uncertainty elsewhere.

Run `test_composite_bound` in [the differential suite](../scripts/test_differential.py)
with `KORUC` set. It checks the axiom report, compiles the proved channel
definition, and compares its table with Pillow on all 16,777,216 byte
triples. `test_endpoint_rounding` sends the tight example through the frame
command. This covers the 8-bit compositing rule used by the observer.
It leaves the accuracy of each renderer's source pixels open.

### Let Koru exercise the same rule

[Regression 8229](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8229_composite_channels/input.k)
declares a single `composite` tor. Its consumer calls the Zig shift/add
implementation and the Lean division implementation on the same bytes.
The test reconstructs each index from its three components and checks the
count before accepting the sweep. Run `./run_regression.sh 8229` with the
Lean variant toolchain installed.

[The proof hook](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8229_composite_channels/post.sh)
reads the Lean definition emitted by that compilation. It proves that
the signed 32-bit arithmetic on byte inputs agrees with the unbounded
`channel` used in the Pillow comparison. It also proves the shift/add
identity for numerators from 0 to 65,025. The Zig machine code is exercised
by the sweep. The theorem about the arithmetic does not verify its compiler.

Two scratch mutations distinguish the controls. Lowering the Zig bias from
128 to 127 first diverged at color 128, alpha 1 and background 0. Zig
returned 0 and Lean returned 1. Starting the loop at 1 instead of 0 made
the coverage check fail even though the two variants still agreed.

## Next experiment

[The Python prototype](../scripts/differential.py) reduces JSON histories
and selects differing saved frames. [Its tests](../scripts/test_differential.py)
exercise proof and mutation controls. On replay, the frame comparator checks
a digest of both decoded views over black and white, plus the frame size.
This catches two renderers drifting together even if every comparison passes.
Rereading saved frames checks the files. To check renderer determinism, the
observer has to capture fresh frames after reset.

The native cases now compare and reduce
live continuation histories with no Python observer. The same reducer works
with ordered traversal and a stateful pulse stream.

In a scratch copy of 518, the same transform as 519 replaced four handwritten
taps. The typed recorders collected the ordered `i32` deliveries and checked
the `usize` terminal against each history length. Both reduced inputs survived
unchanged, `[5,7]` and `[501,500]`. Removing one observer failed the terminal
check. The checked-in 518 remains the independent handwritten control.

## Which releases can a tap see?

[335_064](../tests/regression/300_ADVANCED_FEATURES/335_OBLIGATION_STRESS/335_064_release_before_resume/input.kz)
prints inside the release implementation. Each half delivers three requests.
The first half releases explicitly and the second relies on insertion.
In a scratch copy, add `~import std/taps` at the top and place this before
the first `~mark()` call.

```kz
~tor logged {}
~proc logged|zig { std.debug.print("T\n", .{}); }
~tap(release -> *) |> logged()
```

At `00c3a0f4a` the implementation printed all six releases. Only the explicit
half printed `T` after each release. Removing those three lines reproduced
the untapped output exactly. The emitted handlers both called release and
only the explicit handler called logged. This fits the compiler order in
`koru_std/compiler.kz`, where elaboration precedes automatic discharge in
analysis. Recheck after any change to transform scheduling.

For a test of actual cleanup, observe the release implementation or another
independent effect of disposal. A tap count alone would have reported three
missing releases here. Keep a comparison of tapped and untapped behavior
alongside the count so that an observer which changes execution is detected.

Moving the observation earlier changes the result again. Replace the tap
above with `~tap(acquire -> release) |> logged()`. The untapped program
compiles, but this version fails with `KORU032` on the explicit discharge.
In an isolated standard library, omitting the block that appends `@scope`
to the wrapped continuation in `koru_std/taps.kz` restored the three
observations before the explicit releases. Removing those observations
from the log gave the original trace. Restoring that block brought back
the refusal. This isolates the cause in this example. The marker also
protects outer obligations from observer code, so removing it globally
would need separate isolation tests.

These are distinct outcomes. In the first experiment the recorder missed
real executions. In the second, instrumentation changed which programs
the compiler accepted. Neither result licenses a claim that the original
program leaked a resource.
