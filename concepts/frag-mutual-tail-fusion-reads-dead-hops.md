---
type: belief
id: frag-mutual-tail-fusion-reads-dead-hops
provenance: 2026-07 Lane K ABI-TIER arc, lanek-abi-tier brief; toml_config_parse ps/psws/psstep parser group was the motivating unfused shape
ts: 2026-07-12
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

The boundary that did NOT move is the honest residue: members still need
uniform input fields, a real cycle back to the start event, and a shared
return literal for dead fusion. Cross-shape mutual recursion (the toml
key/section cluster: `keyeq`/`keyw`/`secw` carry `kh`/`sh` hash state the
`{pos}` group lacks) and non-tail recursion (avl insert — the recursive
result feeds a store write before the flow continues) are outside this
machinery entirely; the first needs per-member frame layouts, the second
is flat-continuation territory, not tail-call territory.

Pinned by 320_CONTROL_FLOW/320_201_mutual_group_dead_result_hop, which
exercises both arms: a group whose non-literal terminal keeps the dead
hop a real call, and an all-const group where the head dead hop emits
as bare `continue`.
