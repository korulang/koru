---
type: belief
id: frag-a-tracker-table-is-a-compile-time-projection
provenance: temporal-easing worktree session 2026-12 — LEG 2 temporal-proto-tracks landed koru_std/tracker.kz; the docs/tracker-timelines.md sketch became executable.
ts: 2026-12
tags: [koru, tracker, proto, transform, compile-time, temporal]
---

# A tracker table is a compile-time projection onto proto leaves (belief)

`tracker name on Proto (alias: Type, ...) { ms path mode ... }` is not a new
runtime object. It is a library-block transform that reads the aligned table
once, resolves every header path through the proto registry, validates each
mode against the leaf's kind, and appends one pure sample flow per column.
The declaration site erases to a comment; what remains is ordinary Koru —
`name-pos-x(ms)`, `name-opacity(ms, peak)` — callable, checkable, and free of
any clock, cursor, or history.

The design rulings that fell out of building it:

- **Sparse by construction.** A column exists only where the header names a
  leaf. `pos.y` is untouched not because the sampler skips it but because no
  flow was ever minted for it — the sparse view is the absence of code, not
  a runtime branch.
- **Cells are the diagnostic surface.** `linear` on a bool leaf refuses at
  the mode token; an unknown path refuses at the header cell. Both needed
  real source positions, which meant re-deriving the `{ }` block's text
  anchor from the file on disk — the parser's Source.location sits after
  the closing brace and the backend reporter carries no user lines.
- **Aliases are live, not snapshotted.** A cell naming a declared alias
  becomes a flow parameter re-read on every call; the repeated-ms/different-
  peak sample is the proof that caching by time alone is wrong.
- **Ordering is a wall, not a convention.** Rows must strictly advance in
  ms; equal or backward keys refuse at the ms cell, so "two keys conflict on
  the same path at one time" is unrepresentable rather than diagnosed.

Open: the actions column is validated for shape but not yet lowered —
marker crossing and ordered delivery are the next leg's problem, and the
doc's (previous, current] boundary semantics are still unimplemented.
