---
type: belief
id: frag-a-write-target-reads-the-incoming-cell
provenance: capture array-index emission defect, measured red-first by 320_191 on 2026-12-02
ts: 2026-12-02
---

# A write target reads the incoming cell too (belief)

`captured {}` is simultaneous assignment. That rule is usually stated as a
property of the right-hand sides, but an element write has a second input on
the left: the calculation that chooses *where* the value lands. In
`xs[a.cursor]: v`, `a.cursor` is a read of the incoming cell just as much as
`v` is. If another field in the same block advances `cursor`, the element
write still belongs to the row named by the old cursor.

The tell is a write that "drops" only when read back through the old row. It
did not drop; it landed in the row named by the already-updated scalar. That
misplaces the defect as array-write emission when the actual violation is
ordering: every target address and every value expression must be resolved
against the incoming state before any store lands.

The general claim: **in a simultaneous assignment surface, target computation
is part of the expression surface.** A compiler may stage target addresses,
index values, or whole target expressions by any host-correct mechanism, but
it may not re-read a mutable cell after a sibling store and call the result
snapshot semantics. Analyses over captured writes have the same obligation:
the index is a use site, not punctuation attached to the field name.

## What would correct this belief

- A ruling that Koru element-write indices are evaluated at store time rather
  than as part of the simultaneous update. That would make target indexing a
  deliberately ordered exception, and tests such as 320_191 would need to
  pin that exception explicitly instead of snapshot semantics.
- A separation in the surface grammar between binding a row (`xs[row]`) and
  mutating whatever row is current at commit time. No such spelling exists in
  the pinned capture corpus as of this measurement.
