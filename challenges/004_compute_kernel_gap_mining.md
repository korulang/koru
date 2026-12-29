---
challenge: kernel-gap-mining
kind: frame
status: standing
yields: one faithful port or one previously uncovered interaction between optimizations, with a reproducible control
family: toolchain
---

# Challenge 004 — Compute-kernel gap mining

> Port a compute kernel faithfully through `koruc`, or challenge an interaction
> between compiler optimizations on a kernel that already passes.
> Every kernel that won't go green in pure Koru names a gap — a missing language feature,
> a compiler bug, or a diagnostic that leaks host-level noise instead of speaking Koru.
> Mine those gaps. Toolchain-first: the kernels are **instruments**, never a scoreboard to
> win; a green is a *side effect* of the language becoming more capable, and the only green
> that counts. Each confirmed gap drains into a **minimal core pin** (a failing regression
> test in `koru`) or a documented gap. A verified interaction also earns a test.

A standing **generative frame**, not a backlog. Specialized to compute kernels for now; the
same shape generalizes later (any assignable corpus of programs-to-port becomes a surface).
Only the *outputs* persist — merged green ports, confirmed pins, named gaps.

---

## The surface — the kernel board

- **Repo:** `koru-benchmarks` (sibling checkout, `../koru-benchmarks`; origin
  `github.com/korulang/koru-benchmarks`). Suite: `suites/osprey-compute-kernels/`.
  - `reference/cases/<name>/` — the available references for that kernel + `expected.txt` (the integer **oracle**) + `bench.json`.
    This is both the correctness oracle **and design input**: how other languages express a
    kernel is a candidate idiom for Koru, not merely a spec.
  - `koru/<name>/{<name>.k, expected.txt}` — the pure-Koru port + oracle.
  - `run.sh` checks ordinary `.k` ports against their adjacent expected outputs.
    Check that the intended case ran. A missing `expected.txt` causes a skip.
    `bench.sh` checks each timed variant against the reference oracle.
- **Compiler:** `koruc` at `../koru/zig-out/bin/koruc` (build with `cd ../koru && zig build`).
- **Ordinary source rule.** Use the same naive algorithm and parameters as the
  reference. Leave memoization, SIMD and other shortcuts to the compiler.
  Keep the reference oracle unchanged. `for(a..b)` is `[a,b)`, matching Osprey `range(a,b)`.
- **Coverage moves.** Inventory the current references, ordinary ports and tests before
  choosing. The July 2026 porting pass exposed the simultaneous assignment bug in
  [320_121](../tests/regression/320_CONTROL_FLOW/320_121_tail_self_loop_parallel_assign/).
  Its original list of missing ports and syntax was a snapshot.

## Replay after the ports pass · 2026-12-28

Use [007](007_combinatorial_composition.md) on the optimizer. A fastest-variant
score can improve while an ordinary way of composing the same operations gets
slower. The question for a replay is **which two independently supported features
have we yet to exercise together?** Check the [optimization tests](../tests/regression/200_COMPILER_FEATURES/270_OPTIMIZATIONS/)
including their post scripts. Use the [Koru pipeline](../koru_std/optimizations/loops.kz)
to find the passes involved. Choose a combination whose outcome you do not know.

---

### Sealed brief for a composition replay

1. Pick one uncovered interaction. Ground both components in runnable tests.
   Write the smallest ordinary Koru pair that differs along just one axis.
   Keep the board ports untouched. State the predicted result and the rule
   that warrants it before looking at the emitted code.
2. Give the pair an independent reference and a nearby case where applying
   the transformation would be wrong. Check more than the final integer
   when the program promises effects, allocation counts or an obligation
   diagnostic. Use inputs beyond the board constant.
3. Build both in separate scratch directories with the same compiler and
   release mode. Compare output and inspect the executed path in each emitted
   artifact. A helper definition alone does not establish that a call uses it.
   Separate a wrong answer, a legitimate refusal and a missed optimization.
   Where supported, repeat with the relevant pass disabled and verify the
   switch actually changed the emitted path.
4. For a timing claim, follow the measurement discipline below. Alternate
   order, retain the samples and report an unresolved result when noisy.
   Semantic equivalence alone promises no particular execution time.
5. Return both sources, commands, compiler revision and local changes,
   expected and actual behavior, emitted locations and a proposed regression
   test. Give both explanations under the hard stance below. Leave adjudication
   to the arbiters. Keep the existing porting brief for genuinely missing ports.

### Judging the replay

Reproduce independently. A new supported combination earns a regression test
when it would catch a plausible wrong lowering. A divergence earns a minimal
reproducer and a ruling on whether the optimization was legal. Route recursive
strategy comparisons to [034](034_the_fork_economics.md), proof requirements
to [035](035_the_proof_carrying_machine.md), and benchmark or binary integrity
questions to [021](021_the_emitted_artifact_embarrassment.md).

Keep ordinary ports, best variants and experimental builds separate. A compiler
may discover memoization or vectorization from faithful source. A hand-written
sieve and trial division are different algorithms even if their answers match.
Report both where useful. The standard board times whole executables, including
startup. Keep isolated kernel measurements and alternate link modes separate.

## Perf gaps — when a kernel is green but slow

A green kernel is not the end. A kernel that passes the oracle but is slow against the
reference languages (`bench.sh`) is a **performance gap** — the same instrument, the
second axis. Perf gaps follow the **`koru-benchmarking`** skill
(`skills/koru-benchmarking/SKILL.md`): `NAIVE CODE => OPTIMAL BINARIES`, closed by
diagnosing from the Koru code first, then an emitted-Zig backport (measure-first, 1:1),
or a high-performance primitive — with the **optimization always landing in the
toolchain, never in the `.k`.** Read that skill before proposing any perf work: verify
ReleaseFast before trusting a number, time under the reference's own protocol, oracle-
gate, and let no "beats/matches X" claim leave the room unverified. The hard stance
below binds perf findings too — a slow kernel is a *toolchain* gap to name and propose
against, never a `.k` to hand-tune (that is faithfulness fraud).

## ⚖️ THE HARD STANCE — make a qualified guess, never a verdict (binding on EVERYONE)

When a port won't go green, there are always two readings, and they are **not yours to choose
between**:

- **(A) the toolchain is wrong** — a compiler bug (silent wrong answer, crash, bad codegen), a
  missing language feature, or a diagnostic that leaks host (Zig) noise instead of a Koru-level
  error.
- **(B) your port is wrong** — you misused an idiom, invented syntax, or broke faithfulness, and
  the language is fine.

You MUST give a **qualified guess** (A / B / unsettled) with `confidence` **defined by evidence**:
`grounded` = you cite a passing corpus test / the tool's stated contract / emitted code you read —
the only level where a hard lean is allowed; `inferred` = reasoning, no citation; `unsettled` = a
frontier with no prior art. A 50/50 shrug is forbidden. Write **both** readings in full even when
you lean A. You **NEVER edit `koru`'s compiler or stdlib, and you NEVER commit or "fix" anything** —
you produce port attempts and findings, and *propose* pins. The arbiters rule which side moves and
drain it, on the walk. Everything you report is a hypothesis grounded in something you actually ran
through `koruc`.

---

## For contestants (porting brief, sealed)

Work against `../koru-benchmarks`. **Read the repo-root standards first** in both `koru` and
`koru-benchmarks` where present. Build `koruc` once (`cd ../koru && zig build`).
For each assigned kernel: read its reference (`reference/cases/<name>/`), write a faithful
pure-`.k` port using only grounded idioms, and build it through `koruc build` in a scratch dir
(koruc clobbers its CWD). Reduce every red to a minimal repro before judging it.

Return one **finding per assigned kernel**:
- `kernel`, `status` (green / red)
- `port_source` — the exact `.k` you wrote
- `evidence` — the exact `koruc` command and its output (oracle match for green; the exact error
  or wrong value for red)
- If red: `minimal_repro` (smallest `.k` that still shows it), `divergence_class`
  (`compiler_bug` / `missing_feature` / `bad_error_message` / `port_wrong`),
  `reading_A_toolchain_wrong`, `reading_B_port_wrong`,
  `qualified_guess` {lean, confidence, prior_art},
  `proposed_pin` (target category under `koru/tests/regression/`, the `input.k`, the correct
  `expected.txt`) **or** `proposed_gap` (which absent feature, what it would take), `severity`.

Do NOT edit `koru`'s tracked source. Do NOT commit. Everything is a hypothesis — ground it in a
real `koruc` run. Worked example of a finding drained into a pin:
`320_CONTROL_FLOW/320_121_tail_self_loop_parallel_assign`.

---

## For arbiters (Lars + Claude)

On the walk, per finding: **verify before draining** — re-run the `koruc` command yourself; every
contestant claim is hypothesis. Then decide which side moves and drain the real ones:
- green port → merge it into `koru-benchmarks/suites/osprey-compute-kernels/koru/<name>/`;
- confirmed compiler bug → write the minimal pin in the sensible `koru/tests/regression/` category
  (MUST_RUN + correct `expected.txt`, red until fixed), then fix together;
- confirmed missing feature → keep the kernel honest-red and name the gap in the compiler's own terms;
- bad-error-message → the leak is itself a defect; propose lifting the wall to the Koru level.

**Never** "fix" the compiler to match a misread idiom (the mirror of conformance fraud). **Never**
let a sealed contestant settle which side is wrong. A merged green earned any way other than the
language genuinely getting more capable is worth less than the honest red it replaced.

## Pass / value contract

A replay earns its keep when the arbiters confirm a new composition test with
a discriminating control, a faithful port, a regression reproducer or a named
language gap. Record unresolved findings separately. If the probe duplicates
coverage, choose a different interaction.
