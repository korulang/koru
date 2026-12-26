---
type: belief
id: frag-mutual-tail-fusion-reads-dead-hops
provenance: 2026-07 Lane K ABI-TIER arc, lanek-abi-tier brief; toml_config_parse ps/psws/psstep parser group was the motivating unfused shape; evolved 2026-12-26 lane K param-promo — union-frame lowering for mixed-shape SCCs
ts: 2026-12-26
---

# Mutual tail fusion reads dead-result hops, but only when the skip tail is provably constant

The mutual-group detector's eligibility boundary is wider than "inline
body plus forwarded hop" but still shape-gated. Three additions moved it:

- A **plain-flow member** — `pub tor f {…} -> T` whose `flow.body` is a
  bare invocation hop — joins the group on the same terms as an
  inline-body member. This is what parser impls are: `ps = psws(pos): _
  |> ret0(): _ -> 0` has no inline body at all; the head continuation IS
  the hop.
- A **dead-result hop** (`m(args): _ |> …`) fuses to
  reassign+continue when its continuation is a pure chain of
  `.immediate_impl` invocations ending in bare-return terminals whose
  integer literal equals the single literal every member's
  non-forwarded terminal returns (`group.const_value`). The skip tail is
  then provably the same value the fused loop would return anyway, so
  dropping the call is sound.
- Dead-hop edges to missing or unlowerable targets are **skipped**, not
  fatal — a parser's calls into differently-shaped helpers
  (`{pos,kh}` vs `{pos}`) must not veto the group that does close.

The boundary that did NOT move is the honest residue: a real cycle back
to the start event and a shared return literal for dead fusion.
Non-tail recursion (avl insert — the recursive result feeds a store
write before the flow continues) is outside this machinery entirely —
that is flat-continuation territory, not tail-call territory.

**Evolved 2026-12-26 (lane K param-promo):** uniform input fields is no
longer required. Mixed-shape SCCs fuse through a union frame — one
`__koru_mutual_frame` struct holds every member's input fields deduped
by mangled name (type-identical or the group is refused), each arm
rebinds only its own fields as const copies, and reentries store into
the frame before `continue :__koru_self_loop .<tag>`. Arg exprs still
evaluate in the source arm's scope, so pass-through and computed args
keep call semantics; a hop writes its target's full field set, so each
arm entry finds its own slots defined. This is what closed toml's
`ps → psws → psstep → {skipline|secparse|keyparse→keyw→keyeq} → ps`
cycle (11 fused groups, oracle-exact) and x25519's six-member
`pk/pkfin/pkstep/pxb/pkstepN/pkcp` group.

The frame mode carries one sharp edge the shared-`var` path never had:
**a `name: name` reentry arg is never a no-op.** In shared-var mode the
skip exists because caller and callee share storage; in frame mode the
store IS the cross-arm channel, and the local `name` may be a
body-computed binding that merely collides with the param name
(x25519's `pkstepN` computes `sel` locally, then `pkcp(sel, pass)` —
the old skip left `frame.sel` undefined and the program hashed to
zero). Emit every arg store in frame mode, identity or not; pin
320_205_frame_reentry_shadowed_pass_through.

Pinned by 320_CONTROL_FLOW/320_201_mutual_group_dead_result_hop (both
dead-hop arms), 320_202_mixed_shape_mutual_group (three distinct input
shapes in one SCC), 320_203 (type clash refuses), 320_204 (if-rooted
dead hop), and 320_205 (frame-mode pass-through store).
