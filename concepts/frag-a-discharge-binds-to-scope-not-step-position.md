---
type: belief
id: frag-a-discharge-binds-to-scope-not-step-position
provenance: measured 2026-12-25 — std/parser:free emitted as an eager step call freed the tree before the arm's produce expression evaluated; Aburo's capline-kind produce reads v.kids[i] fields and crashed on freed nodes. Fixed by emitting `defer` so the discharge fires at scope exit.
ts: 2026-12-25
---

# A discharge primitive binds to scope, not to step position (belief)

`std/parser:free(v)` first shipped as an eager call spliced at the step's
position in the chain. That ordering is wrong for the common case: Koru's
`-> produce` is terminal, so `|> free(v): _ -> { ... v.kids[i] ... }` freed
the tree and *then* evaluated the produce's reads — use-after-free on every
site whose produce projects the parse result, which is most of them. The
first consumer (Aburo's `parse_api.k`, 33 `allocator: koru` sites) crashed in
`capline_kind_event` reading `v.kids[0].kids[1].start` off a freed kids array.

The fix is not a better placement rule — no position inside the chain is
correct for all arm shapes (conditions, mid-chain steps, produce, captured
blocks all read at different times). The discharge emits `defer`, so it fires
when the enclosing block exits: after the produce's return expression has
been evaluated, after every read in the arm, on every exit path including
`break`/`continue`/`return`. Ordering stops being the caller's problem; the
caller names the resource and the scope owns the timing.

## The contract, and its one sharp edge

"Free at scope exit" means a produce may keep reading the tree — but it may
not keep *holding* it. A produce that returns `v.kids`, `v.node`, or any
pointer into the tree hands the caller a dangling reference that frees a few
statements later — silent corruption where the eager call would have crashed
loudly at the read. Every shipped site returns scalar records (i64 fields,
string slices into the *input*, which outlive the tree), so the edge is
documented in `parser.free.kz`'s header rather than guarded: Koru's produce
values are eager, and a tree pointer escaping a `free` scope is the same
class of bug as returning a stack address.

## Why this generalizes past parser

Any future "release this" surface — arena reset, handle close, borrow end —
faces the same choice. Step-position discharge makes the caller sequence
every read by hand and still loses to the produce, which is always last.
Scope-exit discharge is the only ordering that covers the produce for free.
If a construct ever needs *eager* discharge (a loop accumulating frees inside
one scope), that is the case to argue for a second spelling — not to retreat
to step position as the default.
