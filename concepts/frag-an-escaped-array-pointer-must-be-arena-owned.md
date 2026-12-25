---
type: belief
id: frag-an-escaped-array-pointer-must-be-arena-owned
provenance: created in admission-projection pointer-ABI fix (426568c29);
  evolved 2026-12-25 — devin session, aoc-day7 cow-arena exhaustion fix
ts: 2026-12-25
tags: [koru, pointer-abi, cow-arena, emission, lifetime]
---

# An escaped *const [N]i64 must be arena-owned — &local is a defect class

Under the array-pointer migration, every `*const [N]i64` that leaves an
emitted handler — returned in an Output, stored into stream state, or
bound across a call boundary — must reference cow-arena memory. Binding
`&local` (a stack array, a stack Context field, a dead frame slot)
produces a dangling backing that reads repurposed stack contents:
counters one call, return addresses the next.

The admission-projection wrapper was the last un-ported emission path:
its terminal return handed out `&__koru_projection_ctx.<field>` for
array-typed state. scale600 read `prioractivationkeys[0]` as a text
pointer on the terminal call — the stack slot a deeper frame had reused.
Fixed by materializing (`__koru_materialize_array`) at the return site;
the admit path's `&ctx.field` into the handler stays, because handlers
do not retain inputs.

Open question: audit every other emitter that can place `&` of a
non-arena lvalue into a `*const [N]i64` position — the defect class is
"pointer escape", not "capture cell".

The contrapositive bit from the other side (2026-12-25, aburo aoc-day7):
`emitArgs`/`emitSubflowContinuations` materialized every simple-lvalue
array arg into the never-freed cow arena — `a.expr*` `[512]i64` fields
crossing into `expr-project` ~660K times cost 3.96M allocs / 16.28GB and
panicked `cow arena chunks exhausted`. The pointers never escaped: direct
handler calls are synchronous, admission wrappers copy into owned Context
storage themselves, and produce returns keep materializing because their
pointers DO outlive the frame. Call-scoped args now emit `&(x)` — the
same spelling continuation_codegen/visitor_emitter already used; the
defect was copies owed by no boundary, not missing copies. Rule: alias at
the crossing you don't own; copy only where the lifetime demands it —
escape direction decides, uniformly, at every emission site.
