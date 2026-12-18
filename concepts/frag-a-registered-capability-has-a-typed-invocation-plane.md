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
shared queue. The typed plane has two explicit invocation modes. Closed-batch
ordinal invocation collects rows in an invocation-owned fixed batch beside the
terminal receipt and remains the bounded control surface. Streaming ordinal
invocation requires an invocation-scoped admission sink: the collector validates
the same structural effect identity and plain-int payload shape, mints the same
dense producer-local ordinal, and calls the sink synchronously before the
producer emission returns. The producer is never captured as a continuation;
its ordinary native frame remaining on the call stack is the entire reentrancy
mechanism. Terminal outcome receipts remain the only closure evidence in both
modes. Resuming effects, cancellation, multi-arm interleaving, and concurrency
remain outside the plane.

The same identity planes are contract evidence, not private dispatch folklore.
A served scope manifest may present terminal and effect branches in one
vocabulary list only when each row also says its kind and carries the ordinal
plane that kind uses: terminal outcome rows carry the capability-local outcome
ordinal typed receipts report, effect rows carry the dense effect identity
delivery rows report, and `-1` remains the existing non-identity/anonymous
sentinel. Flat branch-array position is not evidence for either plane; a
consumer that needs ordinals from a manifest without these fields must refuse
rather than infer them.

Admission into the streaming plane is compiler-owned when the transition is
pure Koru. An annotated admission tor declares the delivery plane plus flat
state, and the compiler validates that exact shape, emits the invocation-local
context and callback, constructs the sink inside generated Zig, and exposes
only a derived streaming wrapper to user code. User Koru never constructs
`anyopaque`, function pointers, or sink values. The first lane remains
structurally narrow — integer scalars, strings, fixed integer arrays, and
flat nested records — and recursive entry into the generated wrapper is a
compile-time refusal rather than silent state corruption.

Bridge custody is now part of the typed plane, but only behind a bridge-owned
adapter (evolved 2026-12-09). External membrane rows still carry integers:
kind `2` is an opaque numeric bridge activation reference, never the pool
token string and never a pointer. The adapter resolves that reference inside
the bridge's own pool, validates the declared resource type and phantom state
before dispatch, threads the internal token only across the generated typed
dispatcher boundary, and returns fresh activation identity for a pointer
result. Wrong-state, dead, fabricated, wrong-type, malformed-row, unsupported,
and capability-refusal cases are distinct machine failure codes; they are not
panics and not silent zeroes. The first ruled shape remains narrow — one bare
integer or resource result, fixed input rows, fixed delivery rows — and every
wider shape must refuse loudly.

The implementation evidence also sharpened a representation law: pool handle
records are array elements, not stable objects. An adapter must never carry a
`*Handle` across `acquire`, because appending a mint can reallocate the pool
backing store and turn the old pointer into dangling custody. Stable pool ids
and reference ids are the only identities allowed to cross a mint; re-find the
handle after the mutation point when a record is needed.

What would correct this: a future bridge design in which typed evaluator rows
become the primary currency for wire interpretation too, collapsing the two
planes; or a registration ABI that replaces ordinal identity with stable
capability identifiers because ordinal order proved too fragile for shared
multi-runtime membranes.


The delivery width is mode-specific and must not be laundered across modes.
Closed-batch invocation retains the fixed 32-row width; overflow remains a
loud panic because the substrate owns the row and has no honest partial batch
to return. Streaming invocation does not widen or dynamically enlarge that
batch: it removes delivery rows from the terminal projection entirely and
admits each row through the required sink. A streaming projection that exposed
truncated arrays would be a false surface. Reentrant ordinary ordinal
invocation is part of the substrate contract: nested closed-batch dispatch
must explicitly clear the outer sink for its own invocation scope and restore
it on return, so an empty nested delivery context neither joins nor overwrites
the live producer context.
