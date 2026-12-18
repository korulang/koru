---
type: belief
id: frag-kernel-store-mode-opts-out-of-observability-not-correctness
provenance: 2026-11-27 — store-vs-zig emission analysis session; kernel store-mode investigated as the zero-cost rung, index-corruption boundary found unguarded and ruled
ts: 2026-11-27
tags: [koru, kernel, store, indexes, observability, correctness, zero-cost]
---

# Store-mode kernel opts out of observability, not correctness (belief)

`std/kernel` store mode (`kernel:init(store)` + `self`/`pairwise`/`scan`) is
the zero-cost rung over a `std/store:new` store: `k.<field>` lowers to raw
`__koru_store_<s>.<field>[i]` column access — no handle resolve, no
field-switch apply, no announce fan-out, no index maintenance. That is the
feature, not a defect: the rung exists precisely to skip the store's
per-write machinery.

The boundary that makes it honest is *what kind* of machinery gets skipped.

- **Observability — skippable.** Watches, interceptors, reactive announce:
  skipping them loses a *notification*, and the user opted into kernel mode
  knowing notifications don't fire. `390_112` pins this contract.
- **Correctness state — not skippable.** `std/indexes` buckets are a derived
  view the store maintains as an invariant of the column. A kernel write to
  an indexed column doesn't miss a notification — it silently stales the
  index, and later `std/indexes` queries return wrong members with no
  witness. That is corruption, not a degraded mode.

Ruled and enforced 2026-11-27 (KORU190, pin `390_137`): the `kernel:init`
transform collects the store's `std/indexes:store|ordered` declarations and
refuses any write-shaped use of those columns in op bodies (`k.<col>` and
`k.other.<col>`, `=`/`op=` but not `==`). Reads stay legal (`390_138`).
Stores with no indexes pay nothing — the guard only arms when an indexed
column exists.

**Rejected alternatives.** Inline index maintenance inside the kernel loop
reintroduces per-write hash work and duplicates `apply`'s logic — it defeats
the rung and drifts. Rebuild-after is honest but hides an O(n) cost inside
the op; if bulk-mutate-then-reindex becomes a real workload, an explicit
`std/indexes:rebuild` verb is the right shape — user pays knowingly, deferred
until demanded.

**Adjacent fact, pinned not believed:** op bodies are host-syntax statement
text, not Koru — `|> if | then` pipeline syntax is not expressible inside a
kernel body, and malformed bodies surface as Zig syntax errors in emitted
code, not Koru diagnostics (`390_139` pins the weak diagnostic today).
