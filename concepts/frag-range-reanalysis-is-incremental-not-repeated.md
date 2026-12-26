---
type: belief
id: frag-range-reanalysis-is-incremental-not-repeated
provenance: lane K param-promo arc, B20 prerequisite, 2026-12-26 — koru_std/grid.range.kz per-site analyze caches, measured on regexp_search_cap.k (1280 stored sites) and x25519_dh.k (309 sites). CORRECTED same day, lanek-levregress: the decl-path memo moved module-scope -> per-Ctx after stale *EventDecl pointers silently killed every interprocedural proof (levenshtein_dp 19.6 -> 38.1ms).
ts: 2026-12-26
---

# Re-analysis over an append-only item list is incremental, never repeated (belief)

`std/grid:stored` asks the range analysis once per stored site, and each
answer appends two items to the program. The naive shape — rerun the
whole-program fixpoint per site — is quadratic in sites and was the B20
defect: regexp_search_cap.k ground the backend past 10 minutes at 1280
sites (~200ms per analyze), x25519_dh.k past 8.

The fix is not a faster fixpoint — it is refusing to redo monotone work.
Opaque texts are only ever APPENDED by transforms and their cache keys
are source-text slices, which do not move when items are copied, so
their scan results persist at module scope and each re-analysis touches
only the delta: call tokens accumulate in a persistent set (taint is a
union), opaque texts dedup by (ptr,len) before `stripComments` (the
former dominant cost — re-tokenizing the whole shared fragment corpus
per site), and continuation walks carry a visited set because transform
fragments share `*Continuation` pointers with their source flows.

Per-analyze cost on the regexp specimen dropped ~200ms -> ~30ms and the
fixpoint itself converges in 2 iterations once decl lookups are warm.
Total compile: 10min+ (killed) -> 2m54s, oracle-exact. The remaining
floor is `collectDecls` still walking all items per analyze (~20ms) —
a persistent TorInfo table keyed on decl path is the obvious next cut
but was not needed to land the bound.

CORRECTION (same day, lanek-levregress): the B20 commit also memoized
`findEventDeclByPath` results at module scope on the theory that
"appended items never add event decls". Both halves were wrong — stored
sites DO append event_decl/proc_decl units, and fatally the cached value
is a *EventDecl pointing INTO program.items, which appendItems rebuilds
(fresh alloc + copy) on every append. From the second stored site on,
every declFor hit returned a pointer into a dead incarnation:
ctx.tors.get missed, attachImpls marked nothing, joinCall /
callReturnRange / paramEnv went silent, and every interprocedural range
proof died. levenshtein_dp emitted __koru_at where its parent emitted
__koru_wide (5 -> 15 sites) and ran 19.6ms -> 38.1ms ReleaseFast,
oracle-exact — a pure codegen regression a value oracle cannot see. The
decl memo now lives on the per-analyze Ctx: within one analyze the items
array is stable so hits still collapse the rescans, across analyzes each
ctx re-resolves against its own incarnation. 697_033 watchdog: ~174s ->
203s — per-ctx re-resolution is the residual compile-time cost of
correctness.

The general belief: when a transform re-queries a whole-program
analysis over a growing item list, cache by CONTENT STABILITY (append-
only phases), not by invocation count — and "content-stable" means the
cached VALUE survives the rebuild, not just the key. Text slices do;
pointers into the rebuilt array do not. A per-site re-run that only
reads appended data is free; one that re-derives shared state is the
hang; one that caches pointers across incarnations is a silent wrong
answer.
