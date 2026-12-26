---
type: belief
id: frag-range-proven-indices-drop-the-grid-floor
provenance: lane K bounds-elision arc, 2026-11, koru_std/grid.range.kz — extended same arc, store-cell ranges + guard path-refinement, measured on toml_config_parse. Earned on levenshtein_dp: __koru_at fell from hundreds of sites to 3 real uses (fin's data-dependent DP[di] plus two cold literals); the DP inner loop emits 13 instructions per cell with zero bounds branches, matching clang's census, and the bench moved ~0.44x to ~1.15x against clang. Extended on toml_config_parse: __koru_at fell 25 -> 2 (both shared write-unit params), koru 22.1ms -> 20.0ms vs clang 15.3ms.
ts: 2026-12-26
---

# A grid index's floor is discharged by proof, and the proof is whole-program (belief)

`__koru_at` is the default spelling for every `g[i].f` read and `g[i].f: v`
write. Four proof channels now discharge it: the minted cursor name
(`grid:for`/`sweep`), the `0[grid]` write certification, the interval
evaluated against the grid's comptime extent, and — the newest — a
store-cell range table joined across every `std/store:stored` write in the
program, refined per-path by guard conditions. The interval channel is a
fixpoint over the whole program: counted-`for` bindings carry
`[lo, hi-1]`, event params accumulate the union of every call site's
argument range, store cells join every write's evaluated value (self-
referential `st.pos + @intFromBool(st.pos < st.dn)` saturates against the
cell's own bound instead of chasing +1 per pass), and `bot` stays `bot`
until use-mode so an unvisited site never poisons an accumulator.

Guard refinement is path-sensitive, not flow-insensitive: inside the
`then` arm of `if(pos < dn)` the env gains `pos <= dn.hi - 1`, inside
`else` the dual, `and`/`or` short-circuit arms see only the facts their
predecessors established, and a comparison with a `name + const` side
(`p + 1 < dn`) shifts the interval back onto the name. Template-baked
`if ({{ expr }})` conditions are re-lowered segment-wise — the template
renders before the range walk, so the baked text must be split at its
condition and passed through the same bool lowering as a real `expr` arg.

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
- **Self-referential cell joins diverge without a saturating rule.** A
  cursor written `st.pos + 1` (or `+ @intFromBool(...)`) joins +1 per
  fixpoint pass until the iteration cap; only the
  `x + @intFromBool(x < y)` idiom — where the increment IS the guard —
  has a closed form (`hi <= min(x.hi + 1, y.hi)`). Plain `x + 1` cell
  writes are honestly `top`.
- **Store-cell reads need the cell table in EVERY env.** `eval` resolves
  `st.field` through a cells map carried on the env chain; an env built
  without it silently reads `top` and the whole guard refinement starves.

What stays checked is the honest residue: indices computed from grid cell
VALUES (`DP[di]`, `cells[i+1]` under a cursor proof scoped to a different
grid), store cells fed by opaque sources (a grid read into `st.dn`), and
shared write-unit params (`__koru_gwx0` — the unit is param-indexed, the
site proof cannot reach inside it) keep the floor — the pass refuses
rather than approximates.
