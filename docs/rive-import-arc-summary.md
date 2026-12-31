# Rive temporal import arc — summary

Sealed 2026-12-31 on `temporal/rive-hsm` (arbiter t1qh, legs 1–7,
commits d3b2996dc…f725fe7c5). Every measured `.riv` temporal
surface in the corpus either imports and oracle-verifies against
live rive-cpp, or is named below with its blocker class.

## What imports

| surface | mechanism |
|---|---|
| Artboards, timelines, state machines | full scene decode → Koru modules (`import_riv.py`) |
| Nested state machines (HSM-in-HSM) | tree-mode emit; NestedArtboard advance semantics (`router_hsm.py`) |
| KeyFrameDouble tracks | tracker (uniform) or per-property evaluators (eased, fractional ms, non-Node.x: bones, vertices, trim, feather, stroke, gradients, layout, joystick, constraints, text) |
| KeyFrameColor tracks | 4-channel ARGB, uint8 `lround(clamp())` lerp per channel, fused eased variants |
| KeyFrameId/Uint/Bool/String | per-kind `apply()` semantics — discrete holds, enum/string tables, uint interp via `__uround`/`__uintmix` |
| KeyFrameCallback | `fires`/`deltas` tors porting `closestFrameIndex` + `reportKeyedCallbacks` |
| DataBindContext | decodable binding metadata — skipped; `apply()` resolves authored values (verified) |
| Easing | cubic + elastic `.kz` companions porting rive-cpp solver line-for-line |

## Oracle totals (final `check.py` run, commit f725fe7c5)

- **7,040 track samples / 45 assets** + one byte-level edit —
  max error **0.00006144** (f32 storage scale)
- **850 discrete samples / 21 assets** — max error **0.0**
- **424 callback samples / 5 assets** — max error **0.0033**
  (f32 noise inside the 0.02 delta bound; fire counts exact)
- Router schedules, 100 unsplit/split partitions, asset edits,
  reversal/motion cases — all pass; nested HSM 8/8 schedules
  (`router_nested_check.py`)

## Named exclusions

| item | blocker | disposition |
|---|---|---|
| ScrollConstraint prop 891 (`inventory_demo_test_v2`) | live rive-cpp asserts `(!m_content)` in `FileAssetImporter` on embedded contents | table-covered, bool semantics identical to verified siblings |
| LayoutComponentStyle prop 499 gapVertical (`computed_root_transform`) | setter → `markLayoutNodeDirty` → `applyBaseStyle` on yoga style headless import never builds — deterministic SIGSEGV for that object | table-covered; siblings 498/508/512–517 oracle-verify clean |
| Fill/Stroke prop 712 (`echo_show_demo`) | dead key — `CoreRegistry::setDouble` has no case 712, live apply() no-ops | loud exclusion is correct; no observable semantics |
| DataBindContext (typeKey 447) | binding metadata, not a value | skipped in `tracks()`; authored-value semantics verified |

Corpus census: 608 `.riv` files; 168 carry user nested components;
36 carry eased Node.x tracks; all seven keyframe kinds exhaustively
mapped — zero uncovered (type, prop) pairs after leg 7.

## Re-run the gates

```sh
cd probes/rive-temporal
python3 check.py                 # full gate: tracks + discrete + callbacks + router/reversal/motion
python3 router_nested_check.py   # nested-HSM schedules vs live rive-cpp
```

Requires the sibling `../koru-rive` checkout (assets +
`probes/hsm` + rive-cpp headers/libs; `RIVE` resolves as
`ROOT.parent / "koru-rive"`). Observers compile against
`rive-cpp/out/debug` via `router.reference`.

## Probe tooling (`probes/rive-temporal/`)

- `import_riv.py` — `.riv` decode → Koru emit; `tracks()`/
  `generate_tracks()` keyframe-track import; int-addressed
  board/animation selectors for duplicate artboard names
- `check.py` — the gate; `TRACK_CASES`/`DISCRETE_CASES`/
  `CALLBACK_CASES` tables, `replay_samples` (chunks callers at
  150 for Zig's comptime quota)
- `observe_tracks.cpp`, `observe_discrete.cpp`,
  `observe_callbacks.cpp` — live rive-cpp oracles; all apply
  only the queried slot's `KeyedObject` (scoped apply — sibling
  setters can need layout/file context headless import lacks)
- `router_hsm.py`, `router_nested_check.py`,
  `router_nested_observe.cpp`, `router_observe.cpp`,
  `router_playback.py`, `router_check.py` — router/HSM/playback
  oracles
- `census*.zig` — corpus census probes (tracks, animation meta,
  eased/interpolator, keyframe kinds)
- `fixtures/nested_vm_sync/` — nested-VM fixture pipeline
- `REPORT-rive-hsm.md` — per-leg detail, coverage tables, errata

## Parked frontier

VM-instance runtime semantics — Solo activation, VM property
get/set, listener/callback dispatch — is consumer-side runtime,
not import. Named by t1qh as the next arc, not auto-continued.
