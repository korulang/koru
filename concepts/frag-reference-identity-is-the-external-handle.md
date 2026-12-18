---
type: belief
id: frag-reference-identity-is-the-external-handle
provenance: KOPIUM×ABURO W1 bridge-ordinal implementation 2026-12-09 — the
  custody seam needed opaque fixed-i64 denotations without exposing resource
  token strings or holding pool element pointers across mutation
ts: 2026-12-09
tags: [koru, aburo, bridge, custody, obligations, identity]
---

# Reference identity is the external handle; token strings and pool pointers stay inside the substrate (belief)

A custodied value crosses an evaluator membrane as an opaque numeric reference
identity, not as the resource token string the dispatcher resolves and not as a
pointer into the handle pool. The token string is substrate authority content:
the bridge may use it internally to resolve a live resource, but it is not a
program-spellable value and never belongs in evaluator rows. `ref_id` is the
external projection because it is stable, opaque, scope-checkable, and already
the custody identity machinery.

Pool element pointers are not identities. `HandlePool.acquire` appends to
`pool.handles.items`; that append can reallocate the backing array and invalidate
every `*Handle` captured before it. Custody bookkeeping that creates one handle
and then discharges an input handle must carry stable numeric ids across the
append, or re-find the handle afterwards. Holding `*Handle` across `acquire` is
a use-after-reallocation bug even when no resource has yet been destroyed.

## Where this could be wrong

- If `ref_id` minting ever becomes run-local or reusable, foreign-reference
  refusal weakens; the mint must remain monotonic for identity lifetime.
- If a future pool implementation makes handle records stable rather than
  backing-array elements, the pointer hazard disappears mechanically, but the
  representation ruling does not: external rows still carry opaque identity,
  never token bytes.
