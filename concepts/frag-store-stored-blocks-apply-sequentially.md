---
type: belief
id: frag-store-stored-blocks-apply-sequentially
provenance: #35 investigation — astar_maze wrong-answer bisected to a dependent-RHS stored{} block; seqtest.k proves left-to-right application
ts: 2026-12-04
---

# `stored{}` blocks apply left-to-right — later RHS sees earlier writes (belief)

`std/store:stored { st.a: 1, st.b: st.a + 10, st.c: st.b + 100 }` produces
b=11, c=111 — each field's RHS observes the writes before it in the same
block, not the pre-block state. Verified live (seqtest.k, this session).

The ruling for port authors: **never let one stored{} block's RHS depend
on another field written earlier in that block.** Bind intermediates via
`idv` locals and store them in separate steps. astar_maze's hpop carried
`hp_len: hp_len-1` then `sz: hp_len-1` in one block — sz read the
decremented value, an off-by-one that corrupted the heap and killed the
A* frontier ~20 pops in. The "40-field store corruption" hypothesis was
a false lead; 64-field probes read back clean.

Open question: is sequential application the *intended* contract or an
emission accident? It is consistent today; if it is accidental the fix
belongs in the store emitter, not in ports. Until ruled, treat the
sequential semantics as the contract and write accordingly.
