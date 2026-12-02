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
inputs, an optional bare plain-integer outcome payload, payloadless terminal
outcomes, and fixed-row plain-integer effect deliveries (32 rows in the current sample-scale slice) — because custody,
bridge references, optional absence, pointers, compound payloads, resuming
effects, and failure vocabulary are separate semantic planes. Anything outside
the ruled shape must refuse loudly rather than fall back to text, AST
machinery, or zero values.

Effect emissions are invocation evidence, not terminal outcomes and not a
shared queue. A registered producer runs synchronously to completion; the
delivery rows it fires are collected in an invocation-owned closed batch and
carried beside the terminal receipt. Effect identity is structural rather than
spelling-shaped, and emission ordinals are dense producer-local evidence. This
is a bounded membrane transport slice, not a ruling that general Koru effects
are batch semantics: interleaving, resumption, cancellation, unbounded streams,
and consumer reentrancy remain outside the plane.

The same identity planes are contract evidence, not private dispatch folklore.
A served scope manifest may present terminal and effect branches in one
vocabulary list only when each row also says its kind and carries the ordinal
plane that kind uses: terminal outcome rows carry the capability-local outcome
ordinal typed receipts report, effect rows carry the dense effect identity
delivery rows report, and `-1` remains the existing non-identity/anonymous
sentinel. Flat branch-array position is not evidence for either plane; a
consumer that needs ordinals from a manifest without these fields must refuse
rather than infer them.

What would correct this: a future bridge design in which typed evaluator rows
become the primary currency for wire interpretation too, collapsing the two
planes; or a registration ABI that replaces ordinal identity with stable
capability identifiers because ordinal order proved too fragile for shared
multi-runtime membranes.


The delivery width is part of the typed plane's honesty boundary. Widening
only the invoke-ordinal projection while leaving the invocation-local
collector narrower is incoherent: the first sample-scale measurement panicked
in the collector even though the projection type appeared wider. Both planes
therefore carry the same fixed 32-row delivery width. That width exists to
cover the public 21-line closed sample with margin inside a fixed-row tracer;
it is not evidence for unbounded streams, paging, resumption, or incremental
admission. Capacity overflow remains a loud panic because the substrate owns
the row and has no honest partial batch to return.
