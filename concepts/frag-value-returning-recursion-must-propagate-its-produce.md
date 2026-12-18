---
type: belief
id: frag-value-returning-recursion-must-propagate-its-produce
provenance: xu-crosslang porting hit the wrapper-tor produce-discard five times (algorithm_search, treap_ops x3, avl_tree x4); ledgered as toolchain-gaps #41
ts: 2026-12-05
---

# A value-returning recursive call must end `: r -> r`, never `: _ -> 0` (belief)

The shape `tor = if(c) | then <chain> | else |> torB(...): _ |> ret0(): _ -> 0`
compiles clean and silently replaces torB's result with 0. Five observed
instances, all runtime-only failures: wrong sums, tree self-cycles
(infinite loops, 5-minute hangs), segfaults from corrupted links. The
compiler cannot warn today because discarding a call result is legal —
the defect is semantic, not syntactic.

The ruling for authors: any tor whose produce type feeds a caller's
value must propagate through every branch — recursive descent ends
`: r -> r`, branch helpers end `: r -> r`, and `-> <literal>` is only
honest for genuinely constant results. The lint ask (gaps #41): a
tail-position discard of a same-typed call result deserves a warning;
worse, `ret0(): _ -> 0` after a value call is a smell the frontend could
name outright. Related: frag-a-midchain-if-step-arm-produce-exits-the-tor
(same if-lowering family — arms that produce exit the chain early).
