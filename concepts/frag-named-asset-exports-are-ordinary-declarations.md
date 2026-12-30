---
type: belief
id: frag-named-asset-exports-are-ordinary-declarations
provenance: temporal-named-asset-exports leg (docs/temporal.md row 6,
docs/named-asset-imports.md) — JSON and sheet front ends emitting the
same pulse three ways; pins 685_015/685_016/685_017
ts: 2026-12-30
tags: [koru, assets, imports, naming, transforms, temporal]
---

# A named asset export is ordinary declarations; the front end maps, the compiler resolves (belief)

The imports doc asks whether an imported transform can expose
file-scoped stores, machines and timelines in time for static name
resolution. The front-end slice answers the shape without new machinery:
the asset's explicit mapping becomes **ordinary, statically named Koru
declarations** — proto schema, action tors, one `std/tracker` table,
and `pub tor <ns>.<name>` dotted wrappers delegating to the flows the
tracker mints. Static resolution then does what it always does; nothing
about the asset path is privileged. That is the whole todo question's
earned half: dotted names (`pulse.weight`, `pulse.cross` — the
`timeline.pulse`/`timeline.cross` shape from the pulse sketch) resolve
and call like any other tor, measured green in 685_015.

Three constraints the mapping must respect, each pinned:

- **Schema and columns are separate asset sections.** If the front end
  minted proto fields from column paths, "reject unknown paths" could
  never fire — the generator would declare whatever it was asked to
  track. `pulse-bad.json` keeps `Pulse { weight }` fixed while a column
  names `bogus`; the generated table still refuses `unknown field
  'bogus'` at the header cell (685_016). The front end translates; it
  does not launder.
- **Dotted and kebab spellings mangle to one Zig identifier.**
  `pulse.weight` and `pulse-weight` both emit `pulse_weight_event` —
  the backend refused the duplicate member until the internal track
  name moved off the export namespace (`pulse-track` mints
  `pulse-track-weight`; `pulse.weight` wraps it). Front ends must route
  internal minted names around the public dotted surface, the same
  collision class as `frag-generated-bindings-join-the-users-namespace`
  but at user-visible spelling, not `__koru_*` internals.
- **Reimport stability is checkable, so check it.** Both front ends
  (JSON asset; CSV sheet + schema sidecar) regenerate byte-identical
  `input.k` in `post.sh` — print/edit/reimport drift fails the diff
  before the trace is even compared. The sheet's blank cells contribute
  no key; `;`-separated action cells keep authored order; actions-only
  instants get a sparse `.` key rather than a synthesized value.

Open: the remaining fronts (Rive `.riv` decode, Renoise pattern
order/repeats/tempo with fractional-time carry, the HSM machine and
scene composition) need surfaces that do not exist — a `.riv` decoder,
an HSM VM, pattern semantics. The todo's deeper question — whether an
imported *transform* (compile-time, not a build script) can append
these declarations early enough for unchanged callers — stays open;
`frag-an-imported-transform-fires-only-on-its-own-home` is the nearest
prior belief. Also open: whether `std/tracker` should grow a
compile-time asset door so the front end lives in `koru_std` instead of
a per-test script.
