# Following a Koru transition from source to execution

**Working audit · 24 December 2026 · main · `1837aafffcc5230f8362ce2cdf21ca7bdd4b7a23`**

The earlier HSM, mock and loop experiments began on main at
`6fe6075a0278cb0573a0092a894bc94fdad9f00e`. Both checkouts had local changes,
including compiler and testing sources. The HSM files were untracked. Runs used
the existing `zig-out/bin/koruc`, local standard library and Zig 0.15.2 on macOS.
We did not rebuild the compiler from either revision. These are observations
of those working trees, not guarantees about a clean checkout or other backends.

The compiler binary present when we checked the reproduction below had SHA-256
`6c929fd2ea85bd0dcb06b384707e2113487267b42303c0e7caab7351844f9605`.

**Start with [the two-row query](#1-follow-two-rows-through-the-compiler).**
It prints both rows and passes its profiler regression while the trace omits
the query that delivered them. Before extending the profiler, decide what
someone selecting that query should be able to see.

The larger question is how independent standard library modules can agree on
which part of a program they mean. A programmer should be able to point to an
arm, ask what it can reach, observe what it did, and reproduce an execution
that broke a rule. Each step needs different evidence.

## Where to resume

| Checkpoint | What we have | Question to settle |
| --- | --- | --- |
| [1. Follow a transition](#1-follow-two-rows-through-the-compiler) | A reproducible gap between the source and trace | What survives a rewrite, and how do we know? |
| [2. Select a path](#2-select-a-path-through-local-trees) | Trellis, tap patterns and several reachability walks | When does a selection cross a call boundary? |
| [3. Observe it](#3-use-the-profiler-to-test-the-selection) | Universal taps, a Chrome trace writer and CCP | Does a trace identify the correct delivery without changing it? |
| [4. State a rule](#4-say-what-must-hold) | Structural laws, prose invariants and the obligation ledger | Which questions can be decided statically? |
| [5. Exercise the rule](#5-make-the-input-domain-explicit) | Test clones, mocks, derived observers and a reducer | Can an author control the world and replay a small failure? |
| [6. Bound the claim](#6-report-what-the-search-established) | An external checker experiment and a local decision example | What would justify an exhaustive verdict? |

This order is a suggestion. The checkpoints are questions to revisit, with
examples that could change the answer. No syntax, shared engine, HSM admission
or compiler change was agreed. When resuming, record the tree, the exact case
and what it established. Keep contrary results and unresolved choices visible.

## 1. Follow two rows through the compiler

[512](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/512_profiler_store_query/input.k)
inserts 10 and 20 into a store, runs this query and then executes an unrelated
`ping` followed by a final print.

```koru
std/store:query(items)
! query e |> std/io:print.ln("v={{ e.v:d }}")
```

The executable printed `v=10` and `v=20` in order. Filtering the trace to
`cat == "transition"` gave these six names, in order.

```text
std.store:insert
std.store:insert
std.io:print.ln
std.io:print.ln
input:ping
std.io:print.ln
```

The [existing check](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/512_profiler_store_query/post.sh)
requires a ping, a print, a closed trace and no profiler self-observation.
The final print alone can satisfy the print check. A passing result tells us
profiling remained active. It says nothing about either row delivery.

### Reproduce from the repository root

Use a fresh directory so the trace and emitted Zig belong to the same run.
The explicit file check prevents the post script from picking up a shared trace.

```sh
(
  set -eu
  export KORU_HOME="$PWD" KORU_STDLIB="$PWD/koru_std"
  export PATH="$PWD/zig-out/bin:$PATH"
  case_dir="$PWD/tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/512_profiler_store_query"
  work=$(mktemp -d)
  echo "$work"
  cp "$case_dir/input.k" "$work/"
  cd "$work"
  export KORU_PROFILE_PATH="$PWD/koru_profile.snapshot.json"
  koruc input.k --profile
  ./a.out
  test -s "$KORU_PROFILE_PATH"
  bash "$case_dir/post.sh"
  python3 -c 'import json
for event in json.load(open("koru_profile.snapshot.json"))["traceEvents"]:
    if event.get("cat") == "transition":
        print(event["name"])'
  grep -nE '__store_sweep(body|run)|write_event_event.handler' output_emitted.zig
)
```

[TapPeel](../koru_std/store.gate.kz#L44) walks past tap-inserted wrappers.
[The query transform](../koru_std/store.query.kz#L240) clones the body from
that point. In this build the emitted sweep loop calls the generated row
handler directly. Inside that handler the print still has a profiler call.
There is no corresponding query delivery record. This establishes one concrete
loss of visibility. The fraction of transforms affected remains unmeasured.

**Next comparison.** Follow the same case with profiling off and on. Compare
output, row order, emitted calls and trace separately. Try zero, one and two
rows, and two query sites with the same body. A single query invocation,
two `! query` deliveries and two executions of a shared handler are different
observations. Decide which the profiler promises before changing the test.

[Site hashes](../src/site_hash.zig) and [`koruc at`](../src/main.zig#L4083)
already address source locations. The resolver can return a coarser match
after edits. Check [310_130](../tests/regression/300_ADVANCED_FEATURES/310_COMPTIME/310_130_at_reports_site_lines/post.sh)
before proposing another addressing scheme. A nearby match is useful for
navigation. A replay needs to know whether it found the intended site exactly.

For each transform examined, record the authored site and arm, the generated
sites, the number of runtime occurrences and any intentional elision. Include
a copied body, a loop, a generated discharge and a compile-time-only decision.
The earlier [release experiment](DIFFERENTIAL_TESTING.md#which-releases-can-a-tap-see)
is a lead to remeasure. A missing tap alone cannot establish a missing release.

## 2. Select a path through local trees

Lars described the program as “a bunch of local trees with choke points.”
Following a continuation within a flow and following a call into another flow
should be distinguishable to the person asking the question.

| Existing mechanism | Scope and evidence |
| --- | --- |
| [Trellis](../koru_std/trellis.kz#L180) | Walks flow trees across modules. Each flow starts a fresh ancestry path. Ordered regex arms match whole paths of invocation names and branch labels. Arguments and bindings are omitted. |
| [Taps](../koru_std/taps.kz#L1000) | Match source and destination patterns at continuations, with opacity rules. [Panic handling](../koru_std/panic.kz#L20) reuses the pattern vocabulary for a different purpose. |
| [armReachesInvocation](../src/ast_functional.zig#L3234) | Starts at one arm, traverses continuations and follows subflow implementations transitively with a visited set. Matching by final name segment can include an unrelated module. |
| [caps](../koru_std/caps.kz#L211) | Starts at a subject and follows keyed calls through flow bodies. Host proc internals remain opaque to this walk. |

**Measured.** [680_012](../tests/regression/600_STDLIB/680_TRELLIS/680_012_trellis_kernel_chain_conforming/input.k)
ran with `x[0]=2 x[1]=3`. [680_013](../tests/regression/600_STDLIB/680_TRELLIS/680_013_trellis_kernel_chain_illegal_depth/input.k)
rejected a nested kernel step at `input.k:38:5`. Trellis already sees deep
local ancestry. Neither case follows a call into a separate implementation.

[690_301](../tests/regression/600_STDLIB/690_STORE/690_301_unrelated_take_query_emits_fast_for/input.k)
printed `took 1` then `see 2`. Its [code check](../tests/regression/600_STDLIB/690_STORE/690_301_unrelated_take_query_emits_fast_for/post.sh)
confirmed a fast loop despite a removal elsewhere. [Store](../koru_std/store.new.kz#L1395)
uses the arm-specific question to choose a loop. A possible false positive
costs performance there. The same false positive could wrongly reject a user's
program if reused as an invariant verdict.

**Selector sketches only.** The CSS analogy is about expressing relationships.
The following spellings have no agreed grammar.

| Sketch | Intended question |
| --- | --- |
| `payment > dispatch` | Is dispatch an immediate continuation? |
| `checkout dispatch` | Does it occur deeper in this local tree? |
| `checkout >> charge` | Can a called implementation reach charge? |
| `payment:branch(approved)` | Which sites handle this outcome? |
| `checkout >> :impure` | Which reachable operations need an effect policy for a test? |

**Next comparison.** Start at one arm. Put the same operation directly in it,
inside a called helper, inside an uncalled sibling and inside a different
module's same-named helper. Add recursion and two callers that resume at
different sites. Ask for the path that explains each match. Returning through
the wrong caller would invent a path. A branch that is structurally present
may still be impossible for a given input. Keep that uncertainty explicit.

## 3. Use the profiler to test the selection

[420_001](../tests/regression/400_RUNTIME_FEATURES/420_PERFORMANCE/420_001_profile_metatype/input.kz)
reported `hello → goodbye → terminal` with nonzero timestamps.
[420_003](../tests/regression/400_RUNTIME_FEATURES/420_PERFORMANCE/420_003_profiler_loop/input.kz)
produced 13 JSON records, eight of them application transitions. The other
five describe lanes and the program envelope.

The [Ultra ticket program](https://ultra.leostera.dev/assets/tickets.ultra)
explicitly probes the count after each sale. Its [published trace](https://ultra.leostera.dev/assets/trace.json)
distinguishes function entry and exit, sale values and allocation counters.
Koru's universal tap already supplies transition observations. A pair of
function boundaries and a value sampled at a particular point answer
different questions. Which of these should a Koru profile expose?

The generated loop contained the branch name `done-inner`. The
[profiler tap](../koru_std/profiler.kz#L283) forwards only source and time.
[CCP](../koru_std/ccp.kz#L108) forwards branch and destination as well.
These are two distinct ways information can disappear. In the loop the
writer discards a field. In 512 the query delivery never reaches the writer.

The [writer](../koru_std/profiler.kz#L137) labels the interval until the next
observation with the previous source. That interval may include the next
operation and recording overhead. The final bar gets a synthetic microsecond.
The recorder also shares mutable state. Neither per-operation self time nor
concurrent recording accuracy follows from the two passing runs.

**Next comparison.** Give two branches identical payloads and different
destinations. Require the trace to distinguish them. Put a known delay in
one operation and check where the time appears. Check repeated and parallel
deliveries against an independent count before relying on a timeline.

Keep taps observational. Compare behavior, obligations and acceptance with
and without instrumentation. [520](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/520_tap_cannot_consume_observed_obligation/input.kz)
is a candidate negative control for an observer spending custody. Its marker
expects `KORU032`. It was not rerun in this audit. Let specialized modules own
decisions such as interruption, settlement and recovery.

## 4. Say what must hold

[std/invariants](../koru_std/invariants.kz) enumerates prose rules.
`inferred` records a rule intended for judgment. `aspirational` records one
intended to become a check. Preserve that distinction. An executable property
would also need a subject, a point of observation and a way to decide failure.

Consider “a cancelled order cannot be dispatched.” Select a particular order,
define when cancellation takes effect, and say who wins when approval and
cancellation arrive together. Checking that a dispatch call exists requires
no execution. Showing it can occur after cancellation for the same order
requires reasoning about values, state and ordering across calls.

| Question | Evidence that can answer it |
| --- | --- |
| Is this placement legal? | A structural law over local ancestry |
| Could this arm call a disallowed operation? | A resolved call path, with unknown edges reported |
| Was custody discharged along the required paths? | The obligation checker and its diagnostics |
| Did this order violate the rule? | A concrete history with identity and ordering |
| Can any allowed history violate it? | A counterexample or a complete argument over a stated domain |

**Next comparison.** Include one cancelled order and a different approved
order. A global “saw cancellation” flag would wrongly reject the valid dispatch.
Then dispatch the cancelled order through a helper. The rule should identify
the order, the offending call and the earlier event that made it illegal.

## 5. Make the input domain explicit

Lars suggested an opt-in `import std/fuzz` with ranges on transitions. We
found no such standard library module in this checkout. The useful design
question is what the author can control at a selected site.

[std/testing](../koru_std/testing.kz#L381) clones the program, validates and
substitutes mocks, then [walks for impurity](../koru_std/testing.kz#L765).
[395_005](../tests/regression/300_ADVANCED_FEATURES/395_TESTING/395_005_impure_event_error/input.kz)
skipped an unselected arm and named four missing mocks on the failing test.
The backend deliberately panicked and the driver misleadingly reported an
external kill. [395_006](../tests/regression/300_ADVANCED_FEATURES/395_TESTING/395_006_impure_event_fixed/post.sh)
passed with the override and failed as expected when the emitted mock value
changed. [Property equivalence](../koru_std/testing.equivalent.kz) currently
generates seven fixed values for a restricted pure variant comparison.

Impurity alone cannot decide what to replace. A clock may need a scripted
answer. A state update may be the behavior under test. Keep the real decision
and control its inputs. Consider allowed values, branch outcomes, ordered
sequences, clock advances, reset, seed and budget. [Refine](../koru_std/refine.kz)
is relevant to numeric bounds. Deliberately testing a rejected value needs its
own policy.

Two test-local experiments ran successfully here.

* [519](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/519_derive_continuation_observers/input.kz)
  derived observers for local scalar arms. The control printed `agree`.
  At zero both sides delivered two zeros and finished with two. The observer
  reported `[1] ! stop 0 vs ! start 0`. Comparing values alone misses it.
* [518](../tests/regression/300_ADVANCED_FEATURES/360_TAPS_OBSERVERS/518_reduce_continuation_difference/input.kz)
  reduced `[1,5,6,7,1]` to `[5,7]` and `[499,501,501,500,499]` to
  `[501,500]`. The first width arms the second delivery. Closing at equality
  loses a pulse. The reducer searches subsequences of at most 16 inputs,
  preserves the first difference and checks replay stability.

**Next comparison.** Use 499, 500 and 501 to generate bounded histories from
reset. Recover the missing pulse without supplying the failing sequence.
Reject unstable replay. Save the smallest reproduced history, expected rule,
actual arm and replay instructions as an ordinary regression once the intended
behavior is settled. Two implementations can agree and both be wrong.
Use the [existing differential testing proposal](DIFFERENTIAL_TESTING.md#proposed-shared-runner)
for comparison and reduction rather than designing a parallel runner.

## 6. Report what the search established

The inspiration was [Ultra's ticket booth](https://ultra.leostera.dev/).
We ran the site's [WebAssembly checker](https://ultra.leostera.dev/wasm/checker.wasm)
using its [wrapper convention](https://ultra.leostera.dev/assets/wasm.js).
The downloaded checker had SHA-256
`7ab2c936d887bc82b143d62502d3d3f1b41ca113e4ac957ee6a0b822c523e47a`.
The model starts at zero, permits the register to reach three and requires
sales to stay at or below two. Allowing three in the representation makes
the violation observable.

| Guard and checker budget | Observed result |
| --- | --- |
| `sold < 2`, 10,000 | Success, three states, exhaustive |
| `sold <= 2`, 10,000 | Failure with `init → SELL → SELL → SELL` |
| `sold <= 2`, 1 | Success flag, exhaustive false |

The last row used the same broken rule. Report **incomplete** when a budget
runs out without a counterexample. Distinguish it from sampled success,
exhaustion of a finite domain, a reproduced violation and a broken observer.
Record bounds, assumptions, initial state, explored cases and omissions.
An exhaustive model result covers only the modeled behavior.

### A local example that forces a policy decision

The experimental [HSM regression](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/input.kz)
ran and passed its [trace checks](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/post.sh).
Payment and cancellation arrived in one frame. Release first yielded approval.
Reversing edge order yielded cancellation. [The implementation](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/hsm.kz)
chooses the first true edge. The tap sees the selected decision before its
handler acts. The machine also owns persistent cursors, concurrent tracks,
interrupts and settlement. A Koru continuation tree alone does not establish
those semantics.

We hand-modeled the two outcomes in Ultra under a hypothetical rule that
cancellation wins. The release-first model failed at `init → BOTH`. The other
model exhausted its three states. We supplied the outcome of `BOTH` ourselves.
This tested the rule against two assumed outcomes. It did not verify Koru's
implementation or decide which policy is right.

The [HSM discussion](hsm-value-analysis.md), [signal probe](../probes/hsm-signal/input.kz)
and [challenge](../challenges/036_transitions_from_signals.md) were local,
untracked material. We found no settled decision here to park or promote HSM.
An ordinary flow is enough to begin the selection and replay experiments.

**Next comparison.** Ask the same question of the actual program with a
replayable input domain. Deliberately exhaust a tiny budget on a known failure.
Only consider pruning unrelated inputs after showing that the smaller search
retains the failing history, including dependencies hidden in host code.

A later question is whether a live replacement can accept custody of open
resources. [Ultra's live-state work](https://github.com/leostera/ultralang/blob/main/lib/std/live.ultra)
prompted the question. Transferring resource obligations across versions remains
speculative. It is independent of the two-row profiler investigation.
