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
- **Delivery is a caller-driven cursor, not ambient state.** Timed playback uses two flows. `<track>-enter` fires
  the zero-ms calls once, and `<track>-advance(prev, curr)` visits markers
  in (previous, current] in ms order, source order inside an instant. The
  caller holds the cursor; sampling stays pure and a seek is just not
  calling advance. One 0→800 crossing and the split 0→350, 350→350,
  350→800 deliver byte-identical call order because both lower to the
  same per-marker `if (prev < ms and curr >= ms)` guards — the repeated
  boundary is empty by construction, not by bookkeeping.
- **Actions are checked like calls, delivered like code.** Each name
  resolves to a declared `tor` in the track's module at compile
  time — a misspelling refuses at the token with a suggestion, and the
  signature is pinned: zero inputs calls bare, one `u64` input receives
  the crossing ms. The emitted advance body calls the real
  `<name>_event.handler`, so an action's own flow body — including
  re-sampling a column at the crossed instant — runs as ordinary Koru.
- **A sequence needs no property target.** Requiring a dummy property
  would couple the order of calls to a fabricated data model. Keep the
  decision to wait with the caller. An action cell has no continuation
  for an outcome, so let an ordinary flow own that decision. See
  685_021 and 685_022.
