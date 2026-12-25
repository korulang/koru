---
type: belief
id: frag-a-rejected-parse-still-built-a-tree
provenance: measured 2026-12-25 — Aburo aoc-day6 leaked 500 parse-tree allocations under allocator: koru; site-attributed leak scan narrowed it to the end-of-input gate dropping a fully-built __koru_pres.node. Fixed in the parser.kz dispatch splice; pinned by 641_048_partial_match_frees_tree.
ts: 2026-12-25
---

# A rejected parse still built a tree (belief)

`std/parser:parse` has two rejection shapes and they are not the same event.
The grammar returning null means nothing was built — the in-rule discharge
lattice already owns that path. The grammar returning a node whose `end`
falls short of the input means a **complete tree was constructed and then
rejected by the consumption gate** — and until this fix, the error arm took
the parse-error route while the tree stayed allocated. Rejection is not
absence: the resource exists at the moment of construction, one gate before
the moment of refusal, and the obligation follows the value, not the verdict.

The shape hid for the same reason every allocator bug in this arc did —
`c_allocator` cannot see it, and the failure path prints nothing, so the
output-diff detector that catches most missing discharges is blind here too.
Only `allocator: koru` plus the site-attributed GPA scan made it visible, and
the scan's own framing matters: every sampled leak was a *kids array*, never
a node struct, which is what said the walker was fine and the tree was never
reached — orphaned at the gate, not half-freed inside it.

The rule this leaves for any construct that builds-then-validates: the reject
arm inherits the build's obligation. Parse's end-of-input check is the first
such gate; a future admission check, shape validation, or post-parse filter
owes the same accounting, and "the value didn't make it into the result" is
never by itself a discharge. `correct`-worthy observation: a second gate added
to the dispatch without a matching reject-path free reopens exactly this hole,
and 641_048 is the pin that would catch it.

Sibling: [[frag-a-discharge-binds-to-scope-not-step-position]] — that frag is
about *where* a named discharge fires; this one is about *whether* every
abandonment path has one at all.
