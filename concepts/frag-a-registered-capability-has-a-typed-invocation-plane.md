---
type: belief
id: frag-a-registered-capability-has-a-typed-invocation-plane
provenance: Aburo membrane substrate port, 2026-12-01 — the first envelope-ingesting membrane could not honestly reuse the wire dispatcher because its arguments were already typed evaluator evidence
ts: 2026-12-01
tags: [koru, runtime, bridge, capability, dispatch, membrane]
---

# A registered capability has a typed invocation plane, not only a wire invocation plane (belief)

The register block's original dynamic currency was the wire-shaped one: an
`ast.Invocation` carrying argument text, with generated dispatchers parsing
those strings into the tor's typed input. That is correct for interpreted wire,
because the wire genuinely is text. It is not correct for a host membrane that
already holds typed evidence. Re-serializing an integer into text so the
dispatcher can parse it back is not interoperability; it is a loss of custody
over what kind of thing crossed the boundary, and it makes source-shaped
machinery authoritative after evaluation has already done that work.

The ruling is that registration must emit a second, adjacent invocation plane:
typed rows in, the same typed tor handler, the same `DispatchResult` receipt
shape out. The ordinal selecting a capability is registration-order evidence,
not a spelling alias; argument row ordinals are capability-local input ordinals,
not positions in whatever array happened to carry them. Receipt outcome identity
is likewise capability-local structural evidence: a branched outcome is the
ordinal of that outcome in the capability's declaration, while a direct value
has no branched outcome identity and remains distinct from one. This makes an
outcome receipt machine-correlatable without reintroducing outcome spellings as
the dispatch currency.

The substrate slice is still deliberately narrow — fixed-row plain-integer
inputs, an optional bare plain-integer outcome payload, and payloadless terminal
outcomes — because custody, bridge references, optional absence, pointers,
compound outcome payloads, and failure vocabulary are separate semantic planes.
Anything outside the ruled shape must refuse loudly rather than fall back to
text, AST machinery, or zero values.

What would correct this: a future bridge design in which typed evaluator rows
become the primary currency for wire interpretation too, collapsing the two
planes; or a registration ABI that replaces ordinal identity with stable
capability identifiers because ordinal order proved too fragile for shared
multi-runtime membranes.
