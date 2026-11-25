---
type: belief
id: frag-a-surface-gap-claim-is-checked-against-the-tor-list
ts: 2026-11-25
provenance: falsified live during the std/bits commission (2026-11-25) — the dense-bitvector design dossier claimed "no dynamic mutable bitvector" while koru_std/field.kz already shipped new/new-heap/set/strike/strike-wheel/test/clear/free with *Field<field!> phantom obligations, and 2107_prime_sieve_wheel already exercised the wheel sieve green
---

# A surface-gap claim is checked against the tor list

Belief: before designing a new stdlib module for a "missing"
abstraction, grep the `~pub tor` / `~[transform]pub tor` declarations in
`koru_std/*.kz` — the surface list is the ground truth, and it moves
faster than dossiers do. The std/bits design doc was written from a
kernel-war investigation that concluded Koru had "no dynamic mutable
bitvector/arena abstraction"; `std/field` had already shipped exactly
that — dense bits, runtime extent, alloc/free obligations, and a
wheel-strided strike — with a passing 78,498-prime regression pin.

The cost was not a wrong module (std/bits is a legitimately smaller
verb-first surface and its pins are honest), it was a wrong premise:
the perf cell nearly measured a capability gap that did not exist.
field:strike-wheel marks in one compiled proc; per-bit verbs would
have been the slow path the dossier predicted, for a reason the
dossier never saw.

The check is one command: `grep -h "pub tor" koru_std/*.kz`. An absence
claim about the language surface is falsified by that list, in this
tree, this session — the same discipline frag-absence-claims already
keeps for greps, applied to the module index.
