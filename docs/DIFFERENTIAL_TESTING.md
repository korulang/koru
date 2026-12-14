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

## Check a proof alongside the run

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

## First implementation decision

Extend the 8227 pattern with a replayable trace and a reducer before adding
language syntax. Require the two mutations above to produce distinct proof
and runtime reports. Then feed the same runner a saved visual sequence through
a separate comparator. Keep renderer dependencies outside the compiler.
Generalize only the parts both experiments use. Judge the investment by how
often an inexpensive worker can replay, localize and verify a repair unaided.
