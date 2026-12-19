---
type: belief
id: frag-kernel-layout-is-chosen-by-the-transform
provenance: 2026-12-19 — kernelwar layout-chooser commission; cell4 verdict rebuilt same day (SoA −45% serial, 2.4–3.1× adaptive-parallel, bit-identical)
ts: 2026-12-19
tags: [koru, kernel, layout, soa, chooser, observability]
---

# Kernel layout is chosen by the transform, not spelled by the init form (belief)

`std/kernel:init` physical layout is a decision the init transform makes, not a
property the init form dictates. The chooser is a pure function
(`kernelChooseLayout`) called at the one site where `is_store_mode` is already
decided; explain asks the same function so report and emission cannot drift.
Ruled automatic within the envelope — no spelling hatch; explain reporting
chosen-vs-form is the user-visible surface.

The first rung: a literal array-mode dataset above a row-count floor whose ops
are ALL plain `self` emits synthesized SoA columns plus the store-mode op
lowering, with `| computed |>` still returning the array — materialized once
per call. The oracle is bit-identical computed output vs the AoS path on the
same literal (`390_141` pins the checksum); the parallel lowering is the
store-mode machinery `frag-store-kernel-self-parallelizes-bit-identically`
already covers.

Why this is honest rather than a sneaky layout swap: the observability delta
is the SAME CLASS store-mode already carries
(`frag-kernel-store-mode-opts-out-of-observability-not-correctness`) — the
returned slice is a materialized copy, so a caller mutating it no longer feeds
back into the dataset the way the shared static did. That is an opted-out
observability channel, not a correctness hole: kernel writes land on columns
before materialization.

Rejected: cross-form rerouting (literal init -> store-backed init) — it changes
observability wholesale and the store transform has already run by the time
the init transform decides. A spelling hatch — spellings are Lars's; explain
reporting is the surface.

Open: the chooser currently sees only form-level facts (row count, op kinds).
The field-access profile explain computes is the next input — layout choice
should eventually price cache behavior per field, not just row count. The
frontend literal-parse bound (~4MB source,
`koru-frontend-literal-parse-bound-2026-12-19`) sits BEFORE the transform and
is a separate defect — no transform-level refusal can intercept it.
