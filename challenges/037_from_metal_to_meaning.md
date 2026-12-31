---
challenge: from-metal-to-meaning
kind: frame
status: standing
yields: One measured lowering rule with a transfer test and a refusal case, or a reproducible counterexample to a proposed rule
family: toolchain
created: 2026-12-31
---

# 037 · From Metal to Meaning

*Can you teach the compiler something it already knew about the program?*

[004](004_compute_kernel_gap_mining.md) supplies faithful kernels and gaps.
Here the unit of work is one cost in an executed binary. A winning kernel
qualifies too. At 1fd501dc5 an owned tree constructor can acquire its thread
cache once and pass it into recursive construction. The distinction between
a binary builder and a one-child spine is visible in
[682_020](../tests/regression/600_STDLIB/682_TREE/682_020_owned_constructor/post.sh).
That example illustrates a mechanism. A fresh replay needs its own evidence.

---

## The brief (sealed)

You have one unchanged pure Koru program. Find one piece of unnecessary
work in its machine code, explain why it is safe to remove and teach the
toolchain to remove it wherever the same facts hold.

### Choose independently

Read the applicable repository standards and the
[measurement discipline](../skills/koru-benchmarking/SKILL.md). Inspect
existing lowerings and regression tests, including post scripts. Variance
across replays matters. Choose a mechanism or boundary they leave open.
Use an ordinary port under `../koru-benchmarks/suites/{hbench,osprey-compute-kernels}/koru/`
or a comparable application. Preserve its source, inputs, algorithm, expected
outputs, thread count and safety contract. Reject benchmark directories with
`.kz` using the benchmark repository's `scripts/pure-koru.sh`.

### Follow the cost in both directions

1. Pin the compiler, local changes, source hashes, target, tools and flags.
   Build in isolation. Verify ReleaseFast and the independent oracle.
   Predict a cost from the source. A competitor can suggest a better sequence.
   Establish your control with the unchanged Koru compiler.
2. Locate the cost on the executed path. Record the instructions, what makes
   them repeat and the measurement that would expose their removal. Trace
   them through LLVM IR where available, emitted code and the responsible
   lowering to a fact about the original program. Identify any unobserved link.
3. State the rule before changing code. What proves it legal, what invalidates
   it, and what should the machine do differently? Name a competing explanation
   and a test that would distinguish it.
4. Change one thing in a disposable copy. You may edit generated code to test
   causality. Verify the predicted instruction or operation-count change.
   Alternate control and candidate in balanced order on a quiet host. Keep
   raw samples, repeat independently and check outputs. Report loss or noise
   honestly. Stop if the hypothesis fails.
5. For a demonstrated gain, implement the general rule in an isolated
   toolchain at the layer that can justify it. Keep target-specific choices
   conditional. Rebuild from unchanged source without generated edits.
   Revert the rule and verify the effect disappears. Benchmark names, answers,
   input fingerprints and weaker checks disqualify a candidate.

### Three witnesses

| Program | What you must demonstrate |
|---|---|
| Original | The compiler reproduces the measured change and preserves observable behavior. |
| Independent | A different program exercises the same rule. Inspect its executed path and check its output. Varying only the original input is insufficient. |
| Counterexample | Remove a required fact. Show why a forced rewrite would be wrong and verify the safe path or required diagnostic survives. |

Vary inputs beyond board constants. Check intermediate values, effect order,
traps, allocations and obligations where relevant. Add a discriminating
regression that fails before the change and passes after it. Check affected
tests, units and the reference suite's protocol. Separate whole-process
timings from isolated probes. Report time, peak RSS, allocation traffic,
executable size and build time, marking unmeasured quantities explicitly.

### Return one finding and stop

Return a replay command, sources or patch, raw evidence, before/after
instructions, guard and invalidation conditions, and the three witnesses.
Write the explanation a programmer should see in `koruc explain`. Distinguish
a proposed explanation from one the tool emits. Leave shared trees untouched.

A failed hypothesis earns a finding when a runnable counterexample or a
controlled measurement establishes a boundary. An unresolved result stays
unresolved. Name the missing evidence. A scoreboard position alone earns
nothing.

## Adjudication

Reproduce the result independently, inspect the guard and try to break it
with a fresh case. Judge generality and costs before accepting a default or
a selectable variant. Keep the accepted rule and tests in the toolchain.
Only claim a board improvement after a comparable board run. Each replay
starts again from the current compiler.
