---
type: belief
id: frag-watch-body-module-state-roots
provenance: temporal/rive-hsm leg — KORU161 triage of koru-rive/probes/hsm router.k; store.watch.kz purity scan rejected `main_module.lanes[i].ready` as enclosing-flow state
ts: 2026-12-31
---

# A watch body may name module-state qualifiers; `main_module` and `koru_*` are comptime-known roots

The `std/store:watch` transplant-purity scan resolves only the ROOT of
each dotted ident in a watch body: branch bindings, mid-pipe binds,
comptime-known store names, keywords, `__koru_*` internals — and
nothing else. Admission projection qualifies module-level state before
the scan runs: `main_module.<state>` for the main module, `koru_<seg>...`
for imported modules (`buildModulePrefix` in
`src/admission_projection.zig`). A watch body writing a grid cell —
`std/grid:stored { lanes[i].ready: 1 }` — is the same reactive write the
documented store pattern allows, but the scan saw the lowered spelling
`main_module.lanes` and refused it as "runtime state of the enclosing
flow". The consumer's intent was never ambient; the scan simply did not
recognize the compiler's own qualification.

The ruling: **module-state qualifier roots are comptime-known names** —
the same category as store names — and a watch body may name them.
`main_module` matches exactly; `koru_` matches by prefix because every
imported-module prefix is built `koru_<seg>` and the namespace is
compiler-reserved de facto (the same trust `__koru_` already carries).
Flow-local bindings still reject — 690_006's `ctx` pin is unchanged.

The belief: **a purity scan that runs on lowered text must whitelist
the lowered spellings of everything it already considers comptime-known,
or it will refuse legal programs in the compiler's own vocabulary.**
