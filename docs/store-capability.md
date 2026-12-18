# Store capability — a projection of the pins

> **Generated. Do not edit by hand.** Regenerate with
> `node scripts/generate-store-capability.mjs`.
>
> Snapshot: `0a95b18ba @ 2026-11-17T23:15:16+01:00`

Every row is one pin under `tests/regression/600_STDLIB/690_STORE/`.
A pin is either a **capability** (`run` — the store does this and the
output matches) or a **refusal** (`refuse`, a `MUST_ERROR` marker — the
store rejects this at compile time and the refusal matches).

Status uses the harness's own vocabulary and precedence, so this doc
cannot disagree with a run: `BENCHMARK > TODO > SKIP > BROKEN >
SUCCESS+FAILURE > SUCCESS > FAILURE`. `NEEDS_RULING` is not a status —
it is a queue, and a parked question never becomes a pass.

A pin that is not green is **not evidence that the store cannot do**
something. Read its marker: `broken` pins were retired with a reason,
`todo` pins do not run yet, `failure` is the only verdict that claims a
green was expected and did not happen.

## Counts

| pins | success | broken | todo | skipped | failure | untested |
|---:|---:|---:|---:|---:|---:|---:|
| 299 | 277 | 11 | 9 | 0 | 2 | 0 |

Refusal pins: 61 of 68 green.

## Module family

The `~part` joins at the foot of `store.kz` pull these in; the part name
is the filename stem, so this table cannot drift from the tree.

| module | part | KB |
|---|---|---:|
| `store.bulk.kz` | `bulk` | 13 |
| `store.bulkdetect.kz` | `bulkdetect` | 3 |
| `store.bulkemit.kz` | `bulkemit` | 12 |
| `store.bulkjoin.kz` | `bulkjoin` | 5 |
| `store.clear.kz` | `clear` | 5 |
| `store.cols.kz` | `cols` | 14 |
| `store.csemit.kz` | `csemit` | 8 |
| `store.cursor.kz` | `cursor` | 2 |
| `store.default.kz` | `default` | 4 |
| `store.drain.kz` | `drain` | 4 |
| `store.emitnames.kz` | `emitnames` | 3 |
| `store.expand.kz` | `expand` | 7 |
| `store.explain.kz` | `explain` | 22 |
| `store.gate.kz` | `gate` | 25 |
| `store.hostemit.kz` | `hostemit` | 14 |
| `store.hstruct.kz` | `hstruct` | 5 |
| `store.idecls.kz` | `idecls` | 6 |
| `store.igate.kz` | `igate` | 8 |
| `store.index.kz` | `index` | 13 |
| `store.indexwalk.kz` | `indexwalk` | 14 |
| `store.insert.kz` | `insert` | 24 |
| `store.iprov.kz` | `iprov` | 20 |
| `store.ixrefs.kz` | `ixrefs` | 5 |
| `store.keyed.kz` | `keyed` | 2 |
| `store.kinds.kz` | `kinds` | 33 |
| `store.kz` | (driver) | 35 |
| `store.leaf.kz` | `leaf` | 11 |
| `store.lowertext.kz` | `lowertext` | 3 |
| `store.new.kz` | `new` | 411 |
| `store.neworder.kz` | `neworder` | 16 |
| `store.oindex.kz` | `oindex` | 21 |
| `store.plan.kz` | `plan` | 15 |
| `store.preorder.kz` | `preorder` | 5 |
| `store.preordertail.kz` | `preordertail` | 3 |
| `store.prewrite.kz` | `prewrite` | 27 |
| `store.pverbs.kz` | `pverbs` | 40 |
| `store.pwalk.kz` | `pwalk` | 7 |
| `store.qbinds.kz` | `qbinds` | 13 |
| `store.qcaps.kz` | `qcaps` | 8 |
| `store.qcols.kz` | `qcols` | 3 |
| `store.qguard.kz` | `qguard` | 1 |
| `store.qmiss.kz` | `qmiss` | 3 |
| `store.qmisskind.kz` | `qmisskind` | 4 |
| `store.qnone.kz` | `qnone` | 6 |
| `store.qpick.kz` | `qpick` | 6 |
| `store.qrewrite.kz` | `qrewrite` | 14 |
| `store.qsites.kz` | `qsites` | 7 |
| `store.qtail.kz` | `qtail` | 7 |
| `store.query.kz` | `query` | 51 |
| `store.refhome.kz` | `refhome` | 18 |
| `store.refhomeapi.kz` | `refhomeapi` | 1 |
| `store.refs.kz` | `refs` | 3 |
| `store.retqual.kz` | `retqual` | 7 |
| `store.rule.kz` | `rule` | 8 |
| `store.sites.kz` | `sites` | 9 |
| `store.sitetag.kz` | `sitetag` | 2 |
| `store.srefscan.kz` | `srefscan` | 7 |
| `store.stored.kz` | `stored` | 45 |
| `store.stripe.kz` | `stripe` | 3 |
| `store.take.kz` | `take` | 7 |
| `store.uncrossable.kz` | `uncrossable` | 3 |
| `store.view.kz` | `view` | 4 |
| `store.wait.kz` | `wait` | 8 |
| `store.watch.kz` | `watch` | 14 |

## Not green

Every pin that is not `success`, with the reason its marker carries.

| pin | kind | status | reason (marker) | what the pin is |
|---|---|---|---|---|
| `690_017_store_backend_arms_di` | run | todo | IDEA PIN (T8) — DESIGN-GATED (2026-07-05 sweep): `! ?persist` | _(no description)_ |
| `690_018_store_declared_key_addressing` | run | todo | IDEA PIN (O2 head 3) — WALLED on infra (2026-07-05 sweep), corrected | ASPIRATION — TODO idea pin. |
| `690_019_store_batch_insert_fused_cascade` | run | todo | IDEA PIN (residue-tier, no spelling yet): batch insert + full cascade fusion — T2's acyclic comptime cascade DAG topo-sorted and fused into one straight-line body per write site, batches applied column-wise over SoA (SIMD), batch = the transaction envelope. See residue.md. | _(no description)_ |
| `690_020_store_compound_field_types` | run | todo | IDEA PIN (residue-tier, no spelling yet): compound store field types — f32/f64 scalar columns, vec3, mat4x4. Prerequisite for every one-to-one ecs-store benchmark entry; kernel:shape's green f64 fields (390_001) prove the transform substrate already handles float columns — rung one's non-i64 wall is scoping, not architecture. See residue.md. | _(no description)_ |
| `690_050_store_capacity_shape_model` | run | todo | IDEA/RULING PIN (residue-tier, no spelling yet): the store's shape is selected | _(no description)_ |
| `690_191_split_nested_under_split_piece` | run | todo | OWED: a split nested under another split's piece arm inlines without label clash. | PINS: a split nested under another split's piece arm — the deserializer's natural shape (split the dump into records, split each record into fields). |
| `690_274_union_members_fold_to_one_column` | run | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | K1 (2026-09-04): union members expand to folded columns. |
| `690_275_synthesized_kind_tag_round_trip` | run | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | Tag synthesis (write-demand): the store holds Players and Enemies over ONE folded Health column, and because inserts name kinds the store synthesiz... |
| `690_276_unknown_kind_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | A kind must name a seed member. |
| `690_277_missing_kind_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | Once any insert names a kind, the tag exists and every insert must name one. |
| `690_278_is_sugar_reads_kind_by_name` | run | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | `is`-sugar in guards (2026-09-05): the kind tag reads by NAME, so guards never name magic ordinals. |
| `690_279_is_sugar_unknown_member_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | `is` with a member outside the vocabulary refuses loudly, naming the members — the guard-side mirror of 690_276's insert refusal. |
| `690_280_is_sugar_kindless_store_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | `is` on a kindless store refuses loudly: no insert names `kind:`, so there is no tag to read. |
| `690_281_divergent_leaves_kinded_insert_and_narrow` | run | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | Disjoint extra leaves become columns. |
| `690_282_unnarrowed_private_leaf_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | A private leaf is unreadable until the guard names a kind that owns it. |
| `690_283_wrong_kind_private_leaf_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | Narrowing to player does not unlock an enemy-only leaf. |
| `690_284_insert_foreign_leaf_refused` | refuse | **broken** | Sibling-field union (`player: Player, enemy: Enemy` in the store seed) is not the store surface. The signed declaration was `entity: Player \| Enemy`. These pins must not stay green in stdlib. | A kinded insert names only that member's leaves. |
| `690_296_set_pools_kinds_folds_shared_leaf` | run | todo | OWED: std/store:kind + pooled set — kinds have no storage; the set owns capacity; shared leaves fold. | ASPIRATIONAL (design capture 2026-09-06 — red until the surface lands). |
| `690_332_store_write_inside_custom_effect_arm` | run | todo | std/store sites inside user-defined `!`-pulse arms — parked pending the | _(no description)_ |
| `690_350_spawned_context_store_write` | run | todo | OWED-REFUSAL: a store write reachable under a spawn context must refuse — "this store's owner is the pump context; cross-thread mutation routes through a channel to the owner" (ingress-ring semantics). The check is context-coloring propagated through flow/subflow reachability — the same traversal obligation scopes already ride. TODAY the surface can't spell it: spawned work_fns are host Zig; the enforcement fires when generated mutator units are invoked from a spawned context, so this pin lands with the coloring pass. Posture per the doctrine: unknown/mixed context = refuse, never assume-owner — the unanalyzed case fails loud. | _(no description)_ |
| `690_387_store_stored_cross_store_envelope` | run | **failure** | config-error | ASPIRATION — pin (gallery transition spike, 2026-11-06): a multi-field stored{} envelope refuses cross-store writes — "a multi-field envelope write... |
| `690_388_store_mixed_type_columns` | run | **failure** | config-error | ASPIRATION — pin (gallery transition spike, 2026-11-06): a SINGLETON store mixing i64 and f64 columns refuses — "mixed column types in one store ar... |

## Pin index

| # | pin | kind | status | what |
|---:|---|---|---|---|
| 1 | `store_create_stored_watch` | run | success | ASPIRATIONAL (RED by design until std/store rung 1 lands — see DESIGN.md). |
| 2 | `store_watch_guard_producer_if` | run | success | ASPIRATIONAL (RED by design until std/store rung 1 lands — see DESIGN.md). |
| 3 | `store_interceptor_cross_store_sync` | run | success | ASPIRATIONAL (RED by design until std/store rung 1 lands — see DESIGN.md). |
| 4 | `store_no_torn_state` | run | success | ASPIRATIONAL (RED by design until std/store rung 1 lands — see DESIGN.md). |
| 5 | `store_plural_query_watch` | run | success | ASPIRATIONAL (RED by design until std/store rung 2 lands — see DESIGN.md). |
| 6 | `store_reject_watch_body_ambient_context` | refuse | success | _(no description)_ |
| 8 | `store_update_where` | run | success | ASPIRATIONAL (RED by design until std/store rung 2 lands — see DESIGN.md). |
| 9 | `store_chain_envelope_multi_write` | run | success | ASPIRATION — TODO idea pin (Lars 2026-07-05: capture the ideas before the rung-one merge). |
| 10 | `store_multi_watch_same_field` | run | success | ASPIRATION — TODO idea pin. |
| 11 | `store_insert_capacity_full_branch` | run | success | ASPIRATION — TODO idea pin. |
| 12 | `store_reject_cascade_cycle` | refuse | success | ASPIRATION — TODO idea pin (designed rejection). |
| 13 | `store_cross_store_guard_closure` | run | success | ASPIRATION — TODO idea pin. |
| 14 | `store_stripe_scan_firing` | run | success | ASPIRATION — TODO idea pin. |
| 16 | `store_lifecycle_inserted_removed` | run | success | Ruling 5: stores emit inserted/removed/updated, and everything reactive compiles down into these same interceptor branches. |
| 17 | `store_backend_arms_di` | run | todo | _(no description)_ |
| 18 | `store_declared_key_addressing` | run | todo | ASPIRATION — TODO idea pin. |
| 19 | `store_batch_insert_fused_cascade` | run | todo | _(no description)_ |
| 20 | `store_compound_field_types` | run | todo | _(no description)_ |
| 21 | `store_f64_scalar_columns` | run | success | 690_020 TIER 1 spelling pin: scalar column widening — a singleton store with f64 columns (kernel:shape's green f64 precedent, 390_001, applied to t... |
| 22 | `store_distinct_row_types_per_name` | run | success | Pins the load-bearing store guarantee: two stores mint DISTINCT row types at the FLOW level — the generics-by-specialization mechanism. |
| 23 | `store_entity_take_discharger` | run | success | `[entity(<name>)]` opts a store into the per-store disposal contract: `take` mints `<std/store:taken!>` on the synthesized entity type (`Enemy`), a... |
| 24 | `store_entity_take_needs_discharger` | refuse | success | An [entity] store's `take` mints the taken-obligation; a taken entity with no discharger is rejected — the "you can't despawn without saying what d... |
| 25 | `store_reference_reactive_attach` | run | success | The bare `std/store(<name>)` reference form is a PROGRAM-WIDE reactive attach: `std/store(game) ! hp h \|> …` registers a standing rule that fires o... |
| 26 | `store_reference_guarded_reactive` | run | success | A guard expression on the reference reactive-attach fuses into the producer, exactly as it does for a classic guarded watch (690_002) — the referen... |
| 27 | `store_pure_k_reactive_attach` | run | success | The store is a PURE-Koru surface: this whole program — new, the reference reactive-attach with a guard, and writes — is a `.k` file with no `` anyw... |
| 28 | `store_stored_chain_preserves_tail` | run | success | A `stored` write is an ordinary void step: whatever is chained after it with `\|>` must still run. |
| 29 | `store_two_write_interceptor` | run | success | A lifecycle interceptor can carry a MULTI-WRITE body: `removed` here keeps two scoreboard fields coherent in one branch (`alive - 1 \|> kills + 1`). |
| 30 | `store_guarded_plural_reactive` | run | success | A guarded standing reactive rule on a PLURAL store: the `std/store(name)` reference face carries a `when` guard, exactly as it does on a singleton ... |
| 31 | `store_query_sweep_take` | run | success | A query branch can TAKE its matched row — "sweep the dead and remove them". |
| 32 | `store_reject_unused_interceptor_binding` | refuse | success | A lifecycle interceptor that BINDS a row field but never uses it must be rejected — the same KORU100 discipline every other binding obeys (bind it ... |
| 33 | `store_interceptor_binding_used` | run | success | The counterpart to 690_032: when a `removed` interceptor actually USES its bound row field, the binding is legal and the value threads into the body. |
| 34 | `store_entity_take_auto_discharge` | run | success | Pins that an [entity] store's take obligation rides the AUTO-DISCHARGE rails. |
| 35 | `store_entity_ambiguous_discharge_forces_pick` | refuse | success | Pins the ENTITY analogue of 335_020: when a taken Enemy<std/store:taken!> reaches scope exit with TWO events consuming <std/store:!taken>, auto-dis... |
| 36 | `store_entity_cross_module_discharge` | run | success | Pins the CROSS-MODULE entity discharger. |
| 37 | `store_entity_name_shadows_module_heuristic` | run | success | Pins the KNOWN LIMITATION of the writeFieldType co-location heuristic (phantomModuleLooksLikeTypeHome, landed with the cross-module fix f1b0d561): ... |
| 38 | `store_plural_updated_delta` | run | success | PLURAL `! updated { old, new }` — the write-contract lifecycle on rows (Ruling 5: stores emit inserted/updated/removed; this is the plural `updated... |
| 39 | `store_plural_updated_bad_destructure` | refuse | success | WALL: plural `! updated` binds the write contract — the written field's { old, new } images — never row fields. |
| 40 | `store_plural_updated_write_only` | run | success | FIRING DISCIPLINE for plural `! updated`: it observes WRITES and only writes. |
| 41 | `store_arena_live_hp_aggregate` | run | success | THE ARENA, RUNG 4 — a live SUM(hp) aggregate maintained by the store's full lifecycle contract, all three faces of Ruling 5 on one plural store: `i... |
| 42 | `store_verb_inside_effect_branch_body` | run | success | GREEN COVERAGE PIN (2026-07-18): a MOMENTARY store verb (insert) inside an inlined effect-branch body resolves and runs. |
| 43 | `store_multifield_stored_through_cursor` | run | success | RED PIN (2026-07-18): a MULTI-FIELD stored block through the query-row cursor dies with "unknown store '<s>[__koru_qrow]'" — the stored transform m... |
| 44 | `store_stripe_topo_order` | run | success | Plural stripe fires standing rules in depends_on TOPO order (2026-07-18 rung): [name(x)] names a rule (bare idents, module-namespaced), [depends_on... |
| 45 | `store_stripe_inside_effect_body` | run | success | stripe(store) is a MOMENTARY verb: legal inside an inlined effect-branch body (the per-frame firing point — koru-libs raylib bounce.k). |
| 46 | `store_watch_midpipe_bind` | run | success | A mid-pipe `: name` bind inside a store-watch arm must be legal. |
| 47 | `store_entity_take_auto_discharge_under_foreach` | run | success | COMBINATORIAL (challenge 007) — an [entity] store's `<std/store:taken!>` obligation, minted and auto-discharged once PER ITERATION of a generic `fo... |
| 48 | `store_self_foreign_key` | run | success | store SELF-FOREIGN-KEY: a field holds a handle to another row of the SAME store, and the reference round-trips. |
| 49 | `store_plural_mixed_scalar_columns` | run | success | CONTAINER (capacity > 1) with MIXED scalar column types (i64 + f64). |
| 50 | `store_capacity_shape_model` | run | todo | _(no description)_ |
| 51 | `store_capacity_selects_shape` | run | success | CAPACITY selects the store shape (the 690_050 ruling, positive pin). |
| 52 | `store_fixed_char_column` | run | success | FIXED-CHAR column: `char[N]` — a fixed-length byte column in a container. |
| 53 | `store_string_column_roundtrip` | run | success | OWNED-STRING column (B-narrow): a store column holds an owned *std/string:String<std/string:instance!>, threading the obligation through the store ... |
| 54 | `store_reject_bare_obligation_insert` | refuse | success | an owned-string column REJECTS an insert whose value does not hold the live <std/string:instance!> obligation the column consumes. |
| 55 | `store_owned_resource_column` | run | success | generalize B-narrow past std/string: a store column holds an arbitrary owned pointer `*app/lib/res:Resource<owned!>`. |
| 56 | `store_file_open_column` | run | success | the *File<open!> proof: the owned-column generalization on a REAL pre-existing corpus resource (app/fs's *File<opened!>, open!/close — green across... |
| 57 | `store_ambiguous_column_drain` | run | success | ambiguous owned column, discharged via a bolted-on `! discharge` branch. |
| 58 | `store_ambiguous_column_undrained_leaks` | refuse | success | the drain ENFORCEMENT (negative). |
| 59 | `store_single_field_explicit_discharge` | run | success | EXPLICIT field-projection discharge on a SINGLE-field store row. |
| 60 | `query_owned_string_store` | run | success | QUERY over an OWNED-STRING column: the read/react/write rung (Path B). |
| 61 | `react_inserted_owned_string` | run | success | REACT over an OWNED column: an `inserted` lifecycle interceptor fires in the insert write path (690_029) and BORROW-READS the just-inserted owned S... |
| 62 | `write_owned_string_stored` | run | success | WRITE (stored-update) over an OWNED column: replace an owned String in place. |
| 63 | `watch_owned_string_stored` | run | success | WATCH over an OWNED column: a field-watch fires on the stored-WRITE of an owned String, borrow-reading the just-written value. |
| 64 | `write_scalar_in_owned_store` | run | success | MIXED-FIELD WRITE: write a NON-owned (scalar) field of a store that ALSO has an owned column. |
| 65 | `removed_owned_string` | run | success | REMOVED interceptor over an OWNED column: react to a row's deletion, borrow-reading its owned value on the way OUT. |
| 66 | `store_query_nested_in_loop` | refuse | success | MESSAGE-QUALITY PIN (RED until the diagnostic teaches the real constraint). |
| 67 | `store_each_momentary_sweep_nested` | run | success | ASPIRATIONAL (RED until the momentary sweep verb lands) — the store-side of the vaxis RENDER BRIDGE. |
| 68 | `store_sweep_owned_string_nested` | run | success | std/store:sweep over an OWNED-string store, nested, multi-step body. |
| 69 | `store_sweep_row_ordinal` | run | success | PINS (RED, awaiting implementation): a query arm's destructure block is a REQUEST, and its entries carry PREFIX ANNOTATIONS naming what the visit s... |
| 70 | `store_take_empty_branch` | run | success | std/store:take gains an `\| empty` branch — a take on something that is not a live row is a GRACEFUL, handleable outcome, not a panic. |
| 71 | `insert_pun_shorthand` | run | success | PIN — store write blocks support koru's mandatory PUNNING: `insert(todos) { label }` = "column label <- binding label". |
| 72 | `insert_redundant_label_rejected` | refuse | success | PIN — store write blocks reject a redundant `label: label` ("punning is mandatory; write `label`"), same law as koru destructures. |
| 73 | `store_sweep_captures_enclosing_bind` | run | success | std/store:sweep body must capture enclosing mid-pipe binds. |
| 74 | `store_cell_refs_in_if` | run | success | Store cell paths (`ui.sel`) must lower in if/when expressions outside transplanted watch arms — same rewrite watch bodies already get. |
| 75 | `store_cross_store_row_index` | run | success | Cross-store cell as a plural row address: `todos[ui.sel]` — `ui.sel` is a singleton cell, NOT a self-FK column of `todos`. |
| 76 | `store_indexed_field_read_in_stored` | run | success | Indexed field READ in a stored RHS: `todos[ui.sel].done` must lower to the SoA column (`__koru_store_todos.done[…]`), not a bare Zig `todos[…]`. |
| 77 | `store_owned_insert_full_giveback` | run | success | Owned-store `\| full` give-back (690_011's sibling): insert into a full owned-string store reissues column ownership on `\| full` so the caller can f... |
| 78 | `store_read_in_produce_arm` | run | success | A store cell read from a PRODUCE arm — `peek -> s.v`, the bare-return form. |
| 79 | `store_declared_in_imported_module` | run | success | A module OWNS a store: `std/store:new` declared inside an imported module, written and read only from that same module. |
| 80 | `two_stores_one_owned_by_a_module` | run | success | PINS: a store owned by an imported module keeps its qualified cell reference when a SECOND store is declared elsewhere in the program. |
| 81 | `sweep_in_statement_position` | run | success | PINS: `std/store:sweep` is legal in STATEMENT position, not only as a chain step. |
| 82 | `sweep_arm_calls_effect_branch_tor` | run | success | _(no description)_ |
| 83 | `sweep_arm_writes_entity_field` | run | success | PINS: a `! query` arm can WRITE the row it is standing on, not only read it. |
| 84 | `sweep_arm_when_guard` | run | success | PINS: a `when` guard on a `! query` arm actually GATES the arm. |
| 85 | `insert_row_branch_optional` | run | success | PINS: `std/store:insert`'s `\| row` branch is OPTIONAL. |
| 86 | `sweep_arm_binds_its_row` | run | success | PINS: a sweep arm BINDS the row it visits, and every reference goes through that binding. |
| 87 | `nested_sweeps_resolve_independently` | run | success | PINS: nested sweeps resolve independently — a read and a write in the same arm mean the SAME row. |
| 88 | `global_store_export` | run | success | PINS: a store is linkable from ANYWHERE in the program by name, across module boundaries, with no annotation and no qualified path. |
| 89 | `sweep_projection_block_retired` | refuse | success | PINS: the retired projection block is REFUSED, and the diagnostic teaches the binding that replaced it. |
| 90 | `sweep_row_binding_shadows_store_name` | run | success | PINS: rule 4 of the ruleset 690_086 heads — "resolution order: bindings (innermost first) -> module-local stores -> `[global(name)]` stores." A row... |
| 91 | `sweep_row_field_typo_named` | refuse | success | PINS: `<row>.<not-a-field>` is named by the store, not passed to the host. |
| 92 | `stored_row_index_survives_a_remove` | run | success | PINS O10.iii (690_STORE/DESIGN.md): a row handle parked in a store cell keeps naming its row across another row's removal — the stable-handle readi... |
| 93 | `interceptor_payload_reaches_nested_sweep` | run | success | PINS: an interceptor's payload reaches a sweep arm nested in its body. |
| 94 | `unbound_giveback_payload_threads_the_given_row` | run | success | PINS: an unbound `\| full` payload threads THE VALUE THE STORE GAVE BACK, not an enclosing binding of the same type that was already consumed. |
| 95 | `sparse_dispatch_reads_the_active_branch` | run | success | PINS: handling ONE of a callee's several terminals reads the branch that is actually active, not the one the author happened to name. |
| 96 | `refused_store_decl_does_not_cascade` | refuse | success | _(no description)_ |
| 97 | `store_two_column_discharge_keeps_record` | run | success | A store with TWO columns keeps the ROW RECORD in its `! discharge` payload. |
| 98 | `sweep_one_column_owned_row` | run | success | PINS the shape a sweep arm binds when the store has ONE OWNED column. |
| 99 | `unknown_store_still_refuses_under_the_guard` | refuse | success | The control for 690_096's cascade guard: suppression must be NARROW. |
| 100 | `store_one_column_needs_no_field_name` | run | success | A store with ONE column names no field — the store's own name is the name. |
| 101 | `store_one_column_capacity_one` | run | success | The capacity-1 twin of 690_100: a ONE-column singleton names no field either, so the store's name IS the lvalue and the reader. |
| 102 | `watch_arm_on_one_column_store` | run | success | A ONE-column store's watch arm is the STORE. |
| 103 | `watch_arm_names_no_column_teaches` | refuse | success | A ONE-column store's watch arm is the STORE. |
| 104 | `undrainable_column_reports_once` | refuse | success | _(no description)_ |
| 105 | `drain_refusal_names_the_composed_type` | refuse | success | _(no description)_ |
| 106 | `drain_arm_with_the_parameter_written` | run | success | The drain arm, with its parameter written. |
| 107 | `drain_arm_with_the_parameter_omitted` | run | success | The drain arm's binding reaches the call's one unfilled parameter. |
| 108 | `drain_discard_names_no_synthetic_binding` | refuse | success | _(no description)_ |
| 109 | `bare_drain_arm_threads_its_column` | run | success | The drain arm names nothing, and its column threads into the drain call. |
| 110 | `nested_sweep_outer_row_is_readable` | run | success | PINS: the OUTER row binding is readable from inside a nested sweep's body. |
| 111 | `plural_f64_columns_sweep` | run | success | PINS: a CONTAINER whose columns are all f64 — declared, inserted, written through the sweep arm's row, and read back. |
| 112 | `nested_sweep_same_store` | run | success | PINS: a sweep nested inside a sweep over the SAME store — the pairwise shape, N² including the self-pair. |
| 113 | `nested_sweep_rebound_name_shadows` | run | success | PINS: rule 4 of 690_086 for ROW bindings — a nested sweep arm that rebinds the outer arm's name shadows it, innermost first. |
| 114 | `pairwise_f64_displacement_over_store` | run | success | PINS: a pairwise f64 pass over one store — the numeric consumer's shape, end to end. |
| 115 | `stale_row_handle_write_traps` | run | success | PINS O10.iv's HANDLE-SAFETY FLOOR (690_STORE/DESIGN.md), write half: a `stored` write through the handle of a row that was TAKEN traps, naming the ... |
| 116 | `stale_row_handle_read_traps` | run | success | PINS O10.iv's HANDLE-SAFETY FLOOR (690_STORE/DESIGN.md), read half: an indexed field READ (`nodes[a].val` on an expression's value side, the 690_07... |
| 117 | `self_fk_follow_survives_a_remove` | run | success | PINS O10.iii ACROSS A REMOVAL on the self-FK substrate (690_048's missing half): a handle STORED IN A COLUMN keeps naming its row after another row... |
| 118 | `sweep_arm_writes_two_columns` | run | success | PINS: one `stored` block in a sweep arm writes TWO columns of the swept row. |
| 119 | `flattened_mat4_vec3_row` | run | success | PINS: a WIDE all-f64 container — one entity row carrying four flattened ECS components (Transform mat4x4 as 16 columns, Position/Rotation/Velocity ... |
| 120 | `frame_loop_divides_f64_column` | run | success | PINS: compute-shaped arithmetic through the sweep write path — an f64 column written from a rhs with DIVISION and a PARENTHESIZED subexpression rea... |
| 121 | `twenty_six_component_stores` | run | success | PINS: TWENTY-SIX stores live in one program — each declared, inserted, written through its own sweep, and read back, under one compilation. |
| 122 | `presence_column_add_remove` | run | success | PINS: component add/remove expressed as a PRESENCE-COLUMN write — set the bit on every row, observe membership through a guarded sweep, clear it, o... |
| 123 | `overlapping_systems_compose_sequentially` | run | success | PINS: three systems as three back-to-back sweeps over one store, their read/write sets OVERLAPPING on a column — s1 writes vx, s2 reads it into px,... |
| 124 | `store_rebuild_row_by_row` | run | success | PINS: a store rebuilt row by row into a second store — a sweep arm whose body is an INSERT whose literal is fed by ROW PROJECTIONS (`id: s.id`), th... |
| 125 | `multiline_stored_block_two_columns` | run | success | PINS: 690_118's plural stored block with its ONLY change being LINE BREAKS — the two-column write laid out one field per line, the way a consumer f... |
| 126 | `stored_block_reads_pre_state` | run | success | PINS: every rhs in a `stored` block reads PRE-STATE. |
| 127 | `flattened_mat4_inverse_cofactor_expansion` | run | success | PINS: a FULL 4x4 matrix inverse over flattened f64 columns — sixteen outputs under one sweep arm, each rhs the complete cofactor-over-determinant e... |
| 128 | `stored_block_det_column_reused_in_block` | run | success | DEPENDS ON A DEFECT, AND MUST MIGRATE WHEN IT IS FIXED (2026-08-03). |
| 129 | `mat4_inverse_roundtrip_frame_loop` | run | success | DEPENDS ON A DEFECT, AND MUST MIGRATE WHEN IT IS FIXED (2026-08-03). |
| 130 | `chain_bind_reaches_stored_write` | run | success | PINS: a value bound by a chain step REACHES a `stored` write block's rhs. |
| 131 | `swap_via_chain_bind_no_temp_column` | run | success | PINS: a two-column SWAP in one sweep arm, no temporary column — the chain binds the old value, the `stored` block spends it. |
| 160 | `store_f32_column_refuses_f64_narrowing_write` | refuse | success | PINS: the REFUSAL of a cross-width narrowing write — an f64-valued expression (f32 column + f64 column peer-resolves to f64) stored back into the f... |
| 170 | `swap_chain_bind_at_scale` | run | success | PINS: the chain-bind two-column swap (690_131's shape) at store scale — 10,000 rows, swept repeatedly under for-each. |
| 190 | `store_text_dump_thousand_rows_parsed_back` | run | success | PINS: the serialize workload hand-rolled at ecs_bench_suite scale — 1,000 rows dumped to ONE text artifact and parsed back into a second store, the... |
| 191 | `split_nested_under_split_piece` | run | todo | PINS: a split nested under another split's piece arm — the deserializer's natural shape (split the dump into records, split each record into fields). |
| 192 | `insert_literal_reads_store_cell_path` | run | success | PINS: a singleton cell path read in an INSERT literal's rhs. |
| 193 | `stored_envelope_refuses_two_stores` | refuse | success | PINS: the REFUSAL of a multi-field stored envelope spanning TWO stores — the envelope is one atomic unit against one store ((i) chain-envelope, 690... |
| 194 | `store_rebuild_thousand_rows_two_scalar_types` | run | success | PINS: 690_124's row-by-row rebuild at the serialize workload's scale and width — 1,000 rows, THREE columns of two scalar types (id/hp i64, x f64), ... |
| 195 | `owned_column_insert_from_projection` | refuse | success | PINS: an owned column fed from another row's PROJECTION must refuse. |
| 196 | `foreign_row_handle_addresses_sibling_store` | run | success | PINS: a row handle minted by ONE store must not address a DIFFERENT store. |
| 200 | `schedule_overlapping_rules_stripe` | run | success | PINS: ecs_bench_suite's `schedule` as STANDING rules — 690_123's sibling. |
| 201 | `stripe_dependent_rules_whole_passes` | run | success | PINS: a [depends_on] edge orders WHOLE corpus passes, not per-row visits — under the stripe the dependent rule's FIRST firing follows the depended-... |
| 202 | `overlapping_unconstrained_rules_accepted` | run | success | PINS: two standing rules whose WRITE sets overlap on one column, with NO declared edge, are ACCEPTED — no refusal, no demanded [depends_on] — and b... |
| 210 | `fold_summation_order_strict` | run | success | PINS: the summation ORDER of an f64 fold through the sweep arm — strict program order, one row at a time, left to right. |
| 230 | `rule_body_tor_call_writes_foreign_store` | run | success | PINS: a standing rule whose body is ONLY a tor call — `bump(n: e.x)` — reaches a store write through the callee's subflow, and that write LANDS. |
| 231 | `rule_body_insert_skips_standing_rules` | run | success | PINS: where a standing rule's write CASCADES — and where it does not. |
| 232 | `rule_writing_own_store_does_not_reenter` | run | success | PINS: a standing rule that inserts into ITS OWN store — a rule writing its own firing condition — fires once per external insert and does not re-en... |
| 233 | `full_arm_drops_cross_module_obligation` | refuse | success | PIN (documented gap, red on purpose): a NAMED store field holding a CROSS-MODULE obligation loses its phantom through the `\| full` rejection record... |
| 234 | `impl_param_not_captured_into_sweep_arm` | run | success | PARAM CAPTURE LANDED (2026-08-03). |
| 235 | `single_named_owned_field_full_arm` | refuse | success | PIN (documented gap, red on purpose): a store whose ONLY column is a named owned field loses the phantom through the `\| full` rejection record — fr... |
| 236 | `a_rule_is_total_at_its_installation_point` | run | success | A RULE IS TOTAL AT ITS POINT OF INSTALLATION — the claim the whole store surface now rests on, made falsifiable. |
| 238 | `rule_over_owned_string_store` | run | success | PIN (documented gap, red on purpose): a RULE over a store with an owned string column loses the row binding's phantom state. |
| 239 | `query_char_column` | run | success | a char[N] column read through `query`, the read-now verb. |
| 240 | `lifecycle_interceptor_body_runs_its_transforms` | run | success | PINS: a comptime transform at the ROOT of a store lifecycle arm body emits its expansion. |
| 241 | `projection_derived_the_same_down_both_lowerings` | run | success | THE DIFFERENTIAL PIN — one body, two lowerings, one answer. |
| 242 | `brand_zero_is_reserved` | run | success | PINS the handle-validity wall FOR THE FIRST STORE IN THE PROGRAM — the one case where it was off. |
| 243 | `sweep_body_reaches_enclosing_tor_input` | run | success | The ECS spelling of param capture: `pos += vel * dt` across several rows. |
| 244 | `unary_minus_before_a_row_reference` | run | success | PINS: a unary minus in front of a row reference, and the kebab name that must NOT be broken by allowing it. |
| 245 | `indexed_read_in_plural_envelope_and_nested` | run | success | PINS: a handle-addressed READ survives both places it used to be dropped — inside a MULTI-FIELD envelope, and inside another indexed read's INDEX. |
| 246 | `sweep_names_its_own_row_handle` | run | success | PINS: `[id]` — a sweep can name the HANDLE of the row it is visiting. |
| 247 | `rule_names_its_row_handle` | run | success | A STANDING RULE CAN NAME THE HANDLE OF THE ROW IT IS VISITING, and the handle it hands out is RETAINABLE — it still addresses that row after a swap... |
| 248 | `rule_refuses_ordinal_by_name` | refuse | success | `[ordinal]` ON A RULE ARM IS REFUSED BY NAME, WITH ITS OWN REASON — and the reason is the point of this pin, not the refusal. |
| 249 | `write_row_address_reads_a_foreign_store` | run | success | A WRITE'S ROW ADDRESS MAY READ ANOTHER STORE — the write side catching up to the read side by one hop. |
| 250 | `indexed_read_outside_a_write_block` | run | success | A HANDLE-ADDRESSED store read lowers OUTSIDE a write block — in a `{{ }}` interpolation and in an `if` guard, which are the two positions this file... |
| 251 | `stored_butterfly_reads_pre_state` | run | success | PINS the case that decides the semantics rather than merely illustrating it: a BUTTERFLY, where both entries read both fields. |
| 252 | `phantom_borrow_crosses_into_a_query_arm` | run | success | PINS: a phantom-typed BORROW minted outside a sweep is usable INSIDE `std/store:query`'s arm. |
| 253 | `positional_row_addressing_through_a_grid` | run | success | A ROW IS REACHABLE BY POSITION, through a grid of handles. |
| 254 | `indexed_read_in_a_call_argument` | run | success | An indexed store read lowers in a CALL ARGUMENT: `show(value: rows[ix[1].h].v)` passes the column value, two hops deep, to an ordinary tor. |
| 255 | `updated_over_a_char_column` | run | success | `! updated { old, new }` over a char[N] column: the PRE-IMAGE of a fixed-char cell is COPIED, not sliced in place. |
| 256 | `branch_payload_reads_a_store_column` | run | success | A store column read in a BRANCH-RESOLUTION PAYLOAD lowers to the cell, the same as the identical read in the subflow's GUARD one line above it. |
| 257 | `branch_payload_when_a_plural_store_walks_first` | run | success | 690_256's twin, and the ONLY program that discriminates between store.kz's two copies of the whole-program cell-path walk. |
| 258 | `stripe_joins_its_chain_tail` | run | success | PINS: `stripe(s) \|> tail` JOINS the chain — the tail runs after the sweep, on the same contract 690_028 pins for `stored`. |
| 259 | `rule_guard_reads_a_foreign_cell` | run | success | PINS: a rule arm's `when` guard reads a FOREIGN singleton's cell — the cross-store read lowers to the store object, not raw surface text. |
| 260 | `row_read_in_if_condition_under_rule_arm` | run | success | PINS: a ROW-BINDING read in an `if` CONDITION under a rule arm lowers to the column read, both targets, nested depth included. |
| 261 | `char_column_reads_on_the_js_target` | run | success | PINS: a fixed-char column has a JavaScript lowering — the char cell on the JS target IS a string (seeded "", truncated at insert), so a rule-body r... |
| 262 | `row_read_as_host_proc_call_argument` | run | success | PINS: a rule arm's row-binding column read (`e.id`), passed as a call argument to a HOST-BODIED proc, goes through the target's expression lowering... |
| 263 | `lifecycle_arm_names_its_row_handle` | run | success | PINS: `[id]` on a LIFECYCLE arm — the twin of 690_246 (sweep) and 690_247 (rule), in the two places the request block did not reach. |
| 264 | `lifecycle_arm_refuses_ordinal_and_row` | refuse | success | PINS: what a LIFECYCLE arm's request block refuses, and that each refusal says WHICH KIND of no it is — the distinction 690_248 established. |
| 265 | `clear_empties_a_store_and_fires_cleared_once` | run | success | PINS: `std/store:clear` — the bulk twin of `take`. |
| 266 | `clear_refuses_without_an_aggregate_arm` | refuse | success | PINS: `clear` refuses a store whose observer would silently stop being told. |
| 267 | `rule_arm_literal_is_not_a_cell_read` | run | success | PINS: a rule arm's row-reference rewrite stays OUT OF STRING LITERALS. |
| 268 | `a_written_value_builds_text` | run | success | PINS: a written value may BUILD text — a row's text column can be extended, not only replaced with a literal. |
| 269 | `a_templated_write_inside_an_if_arm` | run | success | PINS A HOLE, RED BY DESIGN: a templated write inside an `if` arm emits its value but loses the buffer that value names. |
| 270 | `handle_survives_a_high_generation` | run | success | PINS: a row handle still addresses its own row after a slot has been recycled past the JavaScript encoding's exact-integer range. |
| 271 | `flow_param_shadows_store_name` | run | success | PINS: the 690_086 resolution-order ruleset — "bindings (innermost first) -> module-local stores -> `[global(name)]` stores" — applied to a FLOW'S O... |
| 272 | `shared_health_column_one_extent` | run | success | Slice A (2026-09-04): one Health extent shared across kinds. |
| 273 | `hand_tag_prefigures_synthesized_kind` | run | success | The user's query, hand-tagged. |
| 274 | `union_members_fold_to_one_column` | run | **broken** | K1 (2026-09-04): union members expand to folded columns. |
| 275 | `synthesized_kind_tag_round_trip` | run | **broken** | Tag synthesis (write-demand): the store holds Players and Enemies over ONE folded Health column, and because inserts name kinds the store synthesiz... |
| 276 | `unknown_kind_refused` | refuse | **broken** | A kind must name a seed member. |
| 277 | `missing_kind_refused` | refuse | **broken** | Once any insert names a kind, the tag exists and every insert must name one. |
| 278 | `is_sugar_reads_kind_by_name` | run | **broken** | `is`-sugar in guards (2026-09-05): the kind tag reads by NAME, so guards never name magic ordinals. |
| 279 | `is_sugar_unknown_member_refused` | refuse | **broken** | `is` with a member outside the vocabulary refuses loudly, naming the members — the guard-side mirror of 690_276's insert refusal. |
| 280 | `is_sugar_kindless_store_refused` | refuse | **broken** | `is` on a kindless store refuses loudly: no insert names `kind:`, so there is no tag to read. |
| 281 | `divergent_leaves_kinded_insert_and_narrow` | run | **broken** | Disjoint extra leaves become columns. |
| 282 | `unnarrowed_private_leaf_refused` | refuse | **broken** | A private leaf is unreadable until the guard names a kind that owns it. |
| 283 | `wrong_kind_private_leaf_refused` | refuse | **broken** | Narrowing to player does not unlock an enemy-only leaf. |
| 284 | `insert_foreign_leaf_refused` | refuse | **broken** | A kinded insert names only that member's leaves. |
| 285 | `lone_store_packs_two_placements` | run | success | A lone store PACKS. |
| 286 | `lone_store_two_protos_do_not_fold` | run | success | Two protos in one store are two concepts. |
| 287 | `store_view_projects_shared_leaf` | run | success | A store-view is the projection join. |
| 288 | `view_guard_unknown_kind_refused` | refuse | success | _(no description)_ |
| 289 | `is_guard_on_lone_store_refused` | refuse | success | _(no description)_ |
| 290 | `view_divergent_leaf_refused` | refuse | success | _(no description)_ |
| 291 | `view_private_leaf_unguarded_refused` | refuse | success | _(no description)_ |
| 292 | `view_private_leaf_wrong_kind_refused` | refuse | success | _(no description)_ |
| 293 | `view_insert_foreign_leaf_refused` | refuse | success | _(no description)_ |
| 294 | `capture_chain_product_into_nested_sweep` | run | success | PIN: a chain-transform product bound by `: t` and referenced from inside a NESTED sweep body keeps its record shape. |
| 295 | `bool_column_round_trip` | run | success | A bool proto field lands as a real store column. |
| 296 | `set_pools_kinds_folds_shared_leaf` | run | todo | ASPIRATIONAL (design capture 2026-09-06 — red until the surface lands). |
| 297 | `view_sweep_write_body_reads_leaf` | run | success | A view sweep whose body WRITES to another store, reading the shared leaf in the write expression. |
| 298 | `view_negated_guard_excludes_member` | run | success | Negating an `is`-guard on a view: `e is not Boss` sweeps every member EXCEPT Boss. |
| 299 | `view_compound_guard_picks_two_of_three` | run | success | A compound `is`-guard over a THREE-member view: `e is Player or e is Enemy` picks two of three. |
| 301 | `unrelated_take_query_emits_fast_for` | run | success | ASPIRATIONAL: per-arm take analysis restores the fast `for` on a query whose body does not take. |
| 302 | `store_name_inside_string_literal` | run | success | PIN — the store-name rewriter lowers `<store>.<field>` cell paths in arg text, but it must not touch STRING LITERALS: "a tape. |
| 303 | `module_scoped_store` | run | success | A store living in an imported module: insert + query through its tors. |
| 304 | `insert_pipe_continuation` | run | success | A `\|>` step after `insert` is the rest of the pipeline, not an insert branch: the transform must carry it onto the rewritten call. |
| 305 | `query_arm_take_row_cursor` | run | success | A `! query` arm can TAKE its matched row — the query-road twin of 690_031 (which pins `rule` + `! row`). |
| 306 | `query_two_modules_same_arm_line` | run | success | PINS: two modules arming `std/store:query` on the SAME store at the SAME source line must mint distinct synthesized units. |
| 307 | `sweepbody_take_in_module_js` | run | success | _(no description)_ |
| 308 | `for_under_query_arm` | run | success | Nested `for` under a `! query` arm must lower on BOTH lanes. |
| 309 | `store_step_pump` | run | success | The pump slice: `! step` on a one-owned-column store + `std/pump`. |
| 310 | `store_step_needs_owned_column` | refuse | success | `! step` this rung lives on a ONE-OWNED-COLUMN store — the row IS its obligation, which is what lets `\| complete` retire it. |
| 311 | `pump_names_only_step_stores` | refuse | success | A join's `! step` must name a declared `-> i32` unit — the pump composes compile-time-known verbs. |
| 312 | `ifcond_row_read_under_query_sweep` | run | success | PINS: a ROW-BINDING read inside a template-frozen `if` under a `! query` sweep arm lowers to the threaded row input, on both targets. |
| 313 | `pump_idle_arm_fires_on_all_idle_pass` | run | success | `! idle` on `pump:run` — the pump's own effect, fired when a whole pass stepped every live row and nobody progressed (no row answered `\| running` o... |
| 314 | `pump_wait_union_poll` | run | success | `! wait` on `std/store:new` — the interest contract. |
| 315 | `store_query_first_none` | run | success | `! first <row> when <cond>` on std/store:query runs its body on the FIRST matching row and stops the sweep — one visit, not one per match. |
| 316 | `first_stored_write_none_captures` | run | success | `! first` under a tor's inputs — the find-or-join shape. |
| 317 | `explain_reports_pump_composition` | run | success | Test: `koruc explain` on a pump — std/pump's explainer folds the create/join/run sites in document order and reports the composition: participants ... |
| 318 | `explain_reports_pump_refusals` | refuse | success | Test: `koruc explain` answers for a program the compiler REFUSES — explain runs on the pre-transform tree, so an orphan join (no `std/pump:create`)... |
| 319 | `explain_reports_store_composition` | run | success | Test: `koruc explain` on a packed store — std/store's explainer folds the sites (new's capacity and member block, insert/query/watch counts) and re... |
| 320 | `explain_reports_store_participant` | run | success | Test: `koruc explain` on a participant store — `std/store:new` with `! step`/`! wait` exposes `<s>-step`/`<s>-live`/`<s>-wait`, which the pump join... |
| 321 | `store_insert_refine_violation_handled` | run | success | Test: a store column that expands a refined proto field is judged at insert — `std/refine(Server) { port: Port & >1024 }` becomes a `?!violated` gu... |
| 322 | `store_insert_refine_violation_traps` | run | success | Test: an unhandled `?!violated` traps — the insert site handles no panic branch, so auto-discharge synthesizes the @panic arm and the runtime echoe... |
| 323 | `store_insert_refine_clamp_coerces` | run | success | Test: a clamp facet on a packed member leaf normalizes at the insert boundary — `left.health: 250` under `health: Health & clamp(0, 100)` stores th... |
| 324 | `explain_reports_insert_enforces` | run | success | Test: `koruc explain` reports the store's facet verdict — the `facets_declared` row now names enforcement instead of reporting the gap. |
| 325 | `store_insert_refine_js` | run | success | Test: refine enforcement on the JS target — a root-proto store's leaf column carries the met bounds into the generated insert's `?!violated` guard,... |
| 326 | `store_packed_columns_js_refuses` | run | success | PINS: a packed store on the JS target refuses at `new`, loudly. |
| 327 | `index_store_first_survives_take` | run | success | PINS: first-class std/index — `std/indexes:store(players, key)` is a pure AST-data declaration (kernel:shape's `[norun]` pattern): it claims the si... |
| 328 | `index_second_decl_refuses` | refuse | success | PINS: the REFUSAL of a second `std/indexes:store` declaration naming the same store. |
| 329 | `index_decl_no_column_refuses` | refuse | success | PINS: the REFUSAL of a column-less `std/indexes:store` declaration. |
| 330 | `explain_reports_index_plan` | run | success | Test: `koruc explain` reports index routing — the SQL-EXPLAIN namesake rung. |
| 331 | `explain_reports_index_plan_refused` | refuse | success | PINS: `koruc explain` reports a REFUSED index declaration with the transform's own wording. |
| 332 | `store_write_inside_custom_effect_arm` | run | todo | _(no description)_ |
| 333 | `lean_store_elides_handle_machinery` | run | success | THE PER-STORE HANDLE GATE — emitted shape. |
| 334 | `counted_for_insert_lowers_to_bulk_append` | run | success | BULK APPEND — counted `for` whose `! each` body is a single insert into an observation-free store lowers to one hoisted capacity check, indexed col... |
| 335 | `stdlib_name_collision_stays_lean` | run | success | NAME COLLISION — a store whose identifier collides with a koru_std local must still elide handle machinery. |
| 336 | `take_only_rule_lowers_to_drain_sweep` | run | success | DRAIN SWEEP — a rule whose entire `! row` body is `take(s[e])` with a discarded `\| item` payload removes every row the invoked sweep visits. |
| 337 | `reactive_take_mints_dead_handle_resolves_empty` | run | success | DEAD-HANDLE RESOLVE — a standing rule that takes its rows fires inside `insert` itself (per-row, site-gated to declarations after the rule's line),... |
| 338 | `bulk_insert_mints_handles_freelist_order` | run | success | BULK INSERT WITH HANDLES — a counted `for` insert into a store that carries generational handles still lowers to the batched fill. |
| 339 | `take_item_field_as_store_index` | run | success | A `\| item` arm binds the taken row VALUE, so a store-field member of it used as an index — `pool[i.opp]` — resolves the field's stored handle. |
| 340 | `guarded_watch_on_plural_store_fans_out` | run | success | A guarded watch on a PLURAL store: writing the guard field must re-announce the watched field on EVERY live row — plural `__store_announce_<T>` tak... |
| 341 | `index_query_membership_route` | run | success | PINS: `! query <row> when <row>.<icol> == <k>` on an `std/indexes`-declared store routes to the key's membership bucket instead of sweeping — the s... |
| 342 | `indexed_store_bulk_maintains_index` | run | success | PINS: a `for ! each \|> insert` on an INDEXED store takes the bulk append lowering AND keeps the index — the batch emits the bucket join inside its ... |
| 343 | `index_on_i32_column` | run | success | PINS: `std/indexes:store(s, col)` on a non-i64 column — the bucket map's key type follows the column's declared width, not a hardcoded i64. |
| 344 | `comma_less_field_list_names_missing_comma` | refuse | success | PINS: a comma-less multi-line store field list is refused with a diagnostic that names the missing comma — not a fused-column type error. |
| 345 | `store_seed_fused_after_typed_value_refused` | refuse | success | PINS: a store:new seed line whose value is a typed literal `0[i64]` fused with the next column refuses KORU161 naming the missing comma. |
| 346 | `stored_write_fused_dotted_head_refused` | refuse | success | PINS: a stored write block whose second field carries a dotted head — `e.px: 1 e.py: 2` — fuses for want of a comma and refuses KORU161. |
| 347 | `store_seed_nameless_field_refused` | refuse | success | PINS: a seed entry with no name — `: 0[i64]` — is a malformed field, not a column named ''. |
| 348 | `store_insert_fused_after_index_refused` | refuse | success | PINS: an insert value ending in an index `xs[0]` fused with the next field refuses KORU161 naming the missing comma — not a wrong-arity complaint. |
| 349 | `store_keyed_addressing_refused` | refuse | success | PINS: keyed addressing `store[key: value]` refuses at every consumer that would otherwise splice the bracket interior verbatim into `__koru_resolve... |
| 350 | `spawned_context_store_write` | run | todo | _(no description)_ |
| 351 | `pump_retired_unit_fires_once` | run | success | `__pump_<name>_retired_<i>` — the per-participant retirement unit a capture-aware participant emits — fires exactly once, on the first pass whose `... |
| 352 | `pump_retired_needs_live` | refuse | success | A `__pump_<name>_retired_<i>` unit on a join that answers no `! live` can never fire — an immortal participant never retires — so `run` refuses it ... |
| 353 | `schema_field_trailing_comment` | run | success | Pins: a `//` comment trailing a schema field inside a store-new block is transparent — it must not reach the emitted Zig. |
| 354 | `query_on_value_store_names_the_tier` | refuse | success | PINS: `query(name)` on a capacity-1 VALUE store must name the tier the store actually is, not pretend the name is undeclared. |
| 355 | `query_on_tor_names_the_kind` | refuse | success | PINS: `query(name)` on a declared TOR must name what the name actually is. |
| 356 | `query_arm_discharges_record_field_obligation` | run | success | A record-field obligation issued and discharged INSIDE a `std/store:query` arm. |
| 357 | `construct_glyph_in_query_arm` | refuse | success | Glyph discipline, the SWEPT-ARM case — sibling of 400_199 (`=>` on a void effect under a real handler). |
| 358 | `construct_glyph_in_interceptor_arm` | refuse | success | Glyph discipline, the INTERCEPTOR-ARM case — sibling of 690_357 (`=>` in a `! query` sweep arm). |
| 359 | `construct_glyph_in_watch_arm` | refuse | success | Glyph discipline, the WATCH-ARM case — sibling of 690_357 (`=>` in a `! query` sweep arm). |
| 360 | `construct_glyph_in_rule_arm` | refuse | success | Glyph discipline, the RULE-ARM case — sibling of 690_357 (`=>` in a `! query` sweep arm). |
| 361 | `query_fmt_blk_colon_spec_not_binding` | run | success | PINS: inside a `! query s` arm, a `{{ s.ip:s }}` placeholder in an UNQUOTED fmt.blk block must keep its format spec. |
| 362 | `query_field_name_matches_binding` | run | success | a field/arg NAME glued to `:` is not the row binding. |
| 363 | `query_dotted_field_matches_binding` | run | success | `.name` under a query is a field of the OTHER expression, not the row binding. |
| 364 | `query_unclaimed_done_arm_refused` | refuse | success | PINS: the REFUSAL of an unclaimed `\| done` branch arm on a `std/store:query` transform site. |
| 365 | `store_scalar_column_subscript_refused` | refuse | success | a store subscript whose index is PROVABLY not a row handle is refused at compile time (KORU161), not left to the runtime brand panic. |
| 366 | `query_in_arm_drops_tail_steps` | run | success | steps chained AFTER a std/store:query step inside an arm body must not be silently dropped. |
| 367 | `subscript_write_in_tail_step` | refuse | success | a `\|>` at the same indent as a `\| row` arm is insert's JOIN (400_210's rule: an unnamed `\|>` after a step's arms rejoins after the dispatch, for ev... |
| 368 | `stored_value_reads_a_char_column` | run | success | a `stored` value expression inside a `query` sweep reads a char[N] column. |
| 369 | `if_mid_arm_keeps_the_insert_row_arm` | run | success | A `\| row` arm written under `\|> insert` is the INSERT stage's own continuation arm — insert declares no event branches, the transform owns it — not... |
| 370 | `each_binding_into_nested_query_guard` | run | success | an `! each` loop binding reaches a nested store query's `when` guard. |
| 371 | `store_cell_read_after_range_dots` | run | success | a store cell read in a `for` iterable lowers, even though the `..` range operator puts a dot immediately before the store name. |
| 372 | `indexed_char_read_string_eql` | run | success | a char-column read through `store[h].field` lowers to the string slice, so it participates in `==`/`!=` literal compares and writes into char colum... |
| 373 | `id_ordinal_binds_in_when_guard` | run | success | `[id]` and `[ordinal]` request binds are visible in the arm's own `when` guard, not only in its body. |
| 374 | `nested_query_arm_rebinds_row_name` | run | success | a nested `! query { [row]s }` destructure REBINDS the row name. |
| 375 | `store_name_with_call_tail_refused` | refuse | success | PINS: the store name mints `__KoruStoreT_<name>` in the emitted program — `evil(x)` reads the call tail into the name and produces `const __KoruSto... |
| 376 | `indexed_read_in_produce_arm` | run | success | an indexed read in a produce arm (`\| then -> s[h].f`) is an `.expression` node, and the plural-store whole-program walk lowers it like every other ... |
| 377 | `index_ordered_range_routing` | run | success | ASPIRATION — TODO idea pin. |
| 378 | `explain_prints_elaborated_output` | run | success | `koruc explain` on a plain store — the `elaborated` section runs the real transform pass on a clone and prints what the pass wrote: the `std/store:... |
| 379 | `index_decl_names_no_store_refused` | refuse | success | PINS: the REFUSAL of an `std/indexes` declaration naming a store that is never declared. |
| 380 | `index_on_value_store_refused` | refuse | success | PINS: the REFUSAL of an `std/indexes` declaration on a capacity-1 VALUE store. |
| 381 | `second_store_new_refused` | refuse | success | PINS: the REFUSAL of a second `std/store:new` on a name the same module already declared. |
| 382 | `parked_handle_take_names_moved_row` | run | success | PINS O10.iii's take half: a handle parked in a store cell keeps naming its row across another row's take — and stays valid as a TAKE ADDRESS, not o... |
| 383 | `wildcard_arm_bind_refuses_at_sweep` | refuse | success | A wildcard-payload arm binding (`! as g` on capture — the arm's payload is `*`) cannot be typed by lookupBranch, so it cannot cross a store sweep b... |
| 384 | `each_member_iterable_refuses` | refuse | success | An `! each` over a member-expression iterable (`for(bag.items)` — not a range, not an `&[_]T{…}` literal, not a bare `for(name)`) has no element ty... |
| 385 | `zip_delivers_inside_query_sweep` | run | success | Positive pin: `std/control:zip` inside a `std/store:query` sweep arm — the producer's `! each` attaches and delivers `{first, second}` pairs per ro... |
| 386 | `arm_bind_across_sweep_boundary` | refuse | success | The sweep-boundary wall, zip side: a `! each` arm binding read inside a NESTED `std/store:query` sweep body cannot cross — the transplant sees the ... |
| 387 | `store_stored_cross_store_envelope` | run | **failure** | ASPIRATION — pin (gallery transition spike, 2026-11-06): a multi-field stored{} envelope refuses cross-store writes — "a multi-field envelope write... |
| 388 | `store_mixed_type_columns` | run | **failure** | ASPIRATION — pin (gallery transition spike, 2026-11-06): a SINGLETON store mixing i64 and f64 columns refuses — "mixed column types in one store ar... |
