---
type: belief
id: frag-range-proven-indices-drop-the-grid-floor
provenance: lane K bounds-elision arc, 2026-11, koru_std/grid.range.kz. Earned on levenshtein_dp: __koru_at fell from hundreds of sites to 3 real uses (fin's data-dependent DP[di] plus two cold literals); the DP inner loop emits 13 instructions per cell with zero bounds branches, matching clang's census, and the bench moved ~0.44x to ~1.15x against clang.
ts: 2026-11-24
---

# A grid index's floor is discharged by proof, and the proof is whole-program (belief)

`__koru_at` is the default spelling for every `g[i].f` read and `g[i].f: v`
write. Three proof channels now discharge it: the minted cursor name
(`grid:for`/`sweep`), the `0[grid]` write certification, and — the new one —
an interval evaluated against the grid's comptime extent. The interval
channel is a fixpoint over the whole program: counted-`for` bindings carry
`[lo, hi-1]`, event params accumulate the union of every call site's
argument range, and `bot` stays `bot` until use-mode so an unvisited site
never poisons an accumulator.

The failure modes are structural, not numeric:

- **Fragment flows poison joins.** Transform-generated flows
  (`stored`/`sweep` grafts) carry `impl_of = null` and re-walk continuations
  already owned by an impl-carrying flow — under an env that cannot see
  pre-site bindings, every arg evaluates `top` and the join permanently
  widens the callee's accumulator. The tell is pointer identity: a fragment
  shares `*Continuation`s with a named flow; a genuinely anonymous flow
  (top-level `for`/`capture`) owns its continuations exclusively and MUST
  be walked — skipping it starves real join sites.
- **Bundled `.kz` text is program text.** `grid.range.kz` is itself part of
  the analyzed program, so `` `jcell(i, j)` `` inside a doc comment matched
  the opaque-call scan and tainted the user's `jcell` to `top`. Opaque-text
  scans must strip comments before matching `name(`.
- **`bot` promotes to `top` only at use.** Range construction paths
  (`0..la`, call returns) that eagerly widened `bot` turned every early
  fixpoint iteration's empty accumulator into a permanent `top`.

What stays checked is the honest residue: indices computed from grid cell
VALUES (`DP[di]`, `cells[i+1]` under a cursor proof scoped to a different
grid) are data-dependent and keep the floor — the pass refuses rather than
approximates.
