---
type: belief
id: frag-a-recursive-if-then-arm-effects-rerun-per-unwind
ts: 2026-12-08
provenance: 2026-12-08 — ring_buffer port debug; 5M-iter drv printed checksum ~800k times
---

# A recursive if's then-arm effects re-run per unwind frame

When a tor recurses through an `if` whose then-arm carries side-effecting
steps (grid writes that external observers see — prints, accumulators
meant to run once), the then-arm's effects execute once per unwind
frame, not once. Observed: a 5M-deep drv whose then-arm ran
`drain + print` printed the final checksum ~800k times — once for
every drv frame as the recursion collapsed, not once at the bottom.

The rule for porters: keep recursive tors pure — accumulate into
grids, return scalars, and run observable effects at top level after
the recursion returns. Do not put prints or once-only mutations in a
recursive if's then-arm.

Related but distinct: frag-a-midchain-if-step-arm-produce-exits-the-tor
covers produce-terminated arms killing following chain steps; this
covers value-returning arms whose effects replay on unwind. Both are
if-lowering edge semantics — silent wrong-output class.

Open question: is the re-execution intended fork-join semantics
(arm runs on both descend and unwind) or a lowering defect? Ledgered
as toolchain-gaps #39 pending a ruling.
