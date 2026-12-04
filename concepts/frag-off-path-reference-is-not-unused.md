---
type: belief
id: frag-off-path-reference-is-not-unused
provenance: xu-crosslang porting surfaced KORU108+KORU100 double-firing on nested `for ! each` referencing the outer binding; the second diagnostic was derivative noise
ts: 2026-12-04
---

# A binding referenced off-path is not unused — the scope diagnostic owns the story (belief)

KORU100 ("unused binding") asks "was this name ever referenced?" KORU108
("not in scope here — an arm's bindings end with that arm") fires when the
reference exists but sits outside the binding's path. A program can fail the
second while passing the first: the binding IS used, just not where it can
reach.

The ruling: **one root cause, one diagnostic.** When KORU108 has already
named the binding, KORU100 must not also fire — "unused" is false, and the
user would fix the scope error only to discover a second, stale complaint.
`FlowChecker.off_path_refs` records the names KORU108 refused in the current
flow; `validateBindingUsage` consults it before emitting KORU100. Per-name,
per-flow, frontend-only (KORU108's mode) — `.all` mode is untouched.

The generalization for future checks: any "X is missing/unused/undeclared"
diagnostic must first ask whether a *different* diagnostic already explained
the same name. Diagnostic dedup is not cosmetic — a checker that reports two
causes for one mistake trains users to distrust both.

Open question: `{{ }}` interpolation args are opaque to both KORU100's use
scan and KORU108's reference scan — a binding used ONLY inside interpolation
still reads as unused (pv3 shape). If interpolation ever becomes scannable,
both checks inherit it; until then the asymmetry is pinned behavior, not an
oversight to silently fix.
