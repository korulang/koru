---
challenge: transitions-from-signals
kind: generator
status: standing
yields: One runnable Koru application where signal history changes a hierarchical decision, with an observed trace and a counterexample
catalog: transitions-from-signals/*/input.kz
family: behavioral-modeling
created: 2026-12-19
---

# 036 · Transitions from signals

*Can someone new to Koru express a rule once, see it apply throughout a
phase, and explain why a particular sample changed the outcome? Keep the
examples that make this easy to see. Record where the author fought the API.*

## Replay setup

Give each entry an isolated checkout, a local compiler, a copy of the
accepted catalog, and one domain or policy constraint. Keep simultaneous
entries blind. Vary the failure mechanism across runs. The five initial
domains are a press, order fulfillment, network transport, a simulated
rover and a game director. A later replay can choose any new domain.

The first flight uses Koru eed08753f9881a3cec1e09fc6cba7a2e2ee221ed.
Until both modules ship, stage the following experimental inputs under
`koru_std/` in the isolated checkout only. Verify SHA-256 before replaying
this flight. Record any new inputs on subsequent flights.

| File | First source | SHA-256 |
| --- | --- | --- |
| hsm.kz | tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/hsm.kz | 324da8b0f4c68efc3dc5a196883ad5c351d901addfcbea7e0bb27190da8ee65a |
| signal.kz | ~/armored-rail/signal-lab/koru_std/signal.kz | 3bcac6ceed4bfe54b2bf1cdd5de0547475f6041e9a0e896745b93832a76ccbc6 |

Use the rollout probe in `probes/hsm-signal` as a smoke test. Remove the
local signal path override and change app/hsm to std/hsm and koru_app to
koru_std. Check the same fifteen alarm, decision and result lines before
dispatch. Supply the passing source at `probes/036-control/input.kz`.

## The brief (sealed — you are the contestant)

Read CLAUDE.md and AGENTS.md first. Follow the language truth hierarchy.
Inspect passing examples for each unfamiliar shape. The supplied control
in probes/036-control/input.kz has run with this checkout's experimental
std/hsm and std/signal. Read those modules as needed.

Build one small, deterministic Koru application in your assigned domain.
Choose its vocabulary and its inputs yourself. Without an assignment, pick
an uncovered domain and a short slug. Read the accepted entries under
challenges/transitions-from-signals/ first. An absent directory means an
empty catalog. Variance across entries is the most important measure of
success. A renamed rollout adds nothing.

Write only challenges/transitions-from-signals/<slug>/input.kz and check.sh.
You may add one sibling Koru module if it improves authoring. Put the rule
in plain language at the top of input.kz. Name where history lives, what
updates it, and when a decision sees the update. Use std/identity to teach
a reader how to interpret one surprising transition.

### Show the decision

1. Drive real std/signal operations from raw, recorded samples. Use memory.
   Show two histories with the same current sample and different decisions.
   Check a numeric intermediate value and identify the first divergent tick.
2. Use std/hsm to give a parent authority over two independent activities.
   Show a local handoff that leaves its sibling running. Show the parent
   interrupting live work and a separate ordinary completion. Exercise
   simultaneous eligibility and make the winning rule explicit.
3. Use std/taps to observe actual decisions. Check ordered identities, tick,
   live children and single settlement. Relate each selected edge to its
   declared source and target. Produce a small edge list from the executable
   definition that a graph viewer could consume. Avoid a second hand-drawn graph.
4. Change one thing that a plausible implementation could get wrong.
   Run that variant and prove your comparison detects the specific difference.
   Include a passing control. A crash or a hard-coded verdict proves nothing.
5. State the simplest alternative using ordinary Koru flows, stores or
   guards. Identify one piece of repeated policy the hierarchy removes,
   one failure still possible, and the hardest thing to express. Cite the
   code. An honest case against adding the abstraction is welcome.

### Finish

From the checkout root set PATH to put "$PWD/zig-out/bin" first and export
KORU_STDLIB="$PWD/koru_std". Run bash challenges/transitions-from-signals/<slug>/check.sh.
Have it compile with koruc in a fresh temporary directory, run twice, compare
the decision traces and assert the cases above. Keep host code for data,
wiring and checks. The signal and transition decisions must run through
the imported modules. Avoid wall time, network access and manual steps.

Run only this check and directly relevant examples. Wait for foreground
commands to finish. Flag missing sibling dependencies or lib symlinks
pointing outside this worktree. Leave the compiler, libraries, build wiring,
other entries and git history alone. Do not delegate, publish or commit.

Return the paths, reproduction command, observed difference and remaining
friction. If blocked, keep the smallest failing input and exact diagnostic.
Describe any needed deeper change separately. Never weaken a check to pass.

### Human judgment

Can a reader predict the outcome of a new sample from the declaration,
locate the controlling rule and explain a surprising decision from the
trace? Which rules have become impossible to forget? Keep a submission
only after independent replay and human review.
