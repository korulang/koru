---
type: belief
id: frag-range-reanalysis-is-incremental-not-repeated
provenance: lane K param-promo arc, B20 prerequisite, 2026-12-26 — koru_std/grid.range.kz per-site analyze caches, measured on regexp_search_cap.k (1280 stored sites) and x25519_dh.k (309 sites).
ts: 2026-12-26
---

# Re-analysis over an append-only item list is incremental, never repeated (belief)

`std/grid:stored` asks the range analysis once per stored site, and each
answer appends two items to the program. The naive shape — rerun the
whole-program fixpoint per site — is quadratic in sites and was the B20
defect: regexp_search_cap.k ground the backend past 10 minutes at 1280
sites (~200ms per analyze), x25519_dh.k past 8.

The fix is not a faster fixpoint — it is refusing to redo monotone work.
Opaque texts and event decls are only ever APPENDED by transforms, so
their scan results persist at module scope and each re-analysis touches
only the delta: call tokens accumulate in a persistent set (taint is a
union), opaque texts dedup by (ptr,len) before `stripComments` (the
former dominant cost — re-tokenizing the whole shared fragment corpus
per site), continuation walks carry a visited set because transform
fragments share `*Continuation` pointers with their source flows, and
`findEventDeclByPath` results memoize hits AND misses since appended
items never add event decls.

Per-analyze cost on the regexp specimen dropped ~200ms -> ~30ms and the
fixpoint itself converges in 2 iterations once decl lookups are warm.
Total compile: 10min+ (killed) -> 2m54s, oracle-exact. The remaining
floor is `collectDecls` still walking all items per analyze (~20ms) —
a persistent TorInfo table keyed on decl path is the obvious next cut
but was not needed to land the bound.

The general belief: when a transform re-queries a whole-program
analysis over a growing item list, cache by CONTENT STABILITY (append-
only phases), not by invocation count. A per-site re-run that only
reads appended data is free; one that re-derives shared state is the
hang.
