---
type: belief
id: frag-std-guide-carries-dead-teaching-data
provenance: 2026-11-09 — std/guides landed: attach transform + module-as-tor lookup proven end-to-end in 480_001
ts: 2026-11-09
---

# A program can carry dead teaching data on its transitions — harvested by transform, served by key

`std/guides` establishes that a Koru program may attach prose teaching
surfaces to its own transitions as inert AST data: `guides:add(tor -> branch)
{ lesson }` is a `[comptime|transform]` marker whose proc harvests
`(canonical-key, template)` pairs at compile time; `std/guides(tor -> branch)`
is a `pub tor default` lookup returning `| guide template | not-found` with
exact-match-beats-wildcard specificity.

The belief this encodes: **the state machine is enumerable, so pedagogy can
be attached to edges rather than centralized in a prompt.** Every deviating
edge is a declared, addressable site; teaching is dead data until a lookup
asks for it; silence (`not-found`) is the default so lessons cost nothing
until relevant. The same `src -> dest` transition idiom as `std/taps` keeps
the attach syntax consistent with the language's existing edge vocabulary.

Open questions the belief does not yet answer: module-resident `add`
invocations inside impl flows lose their `{...}` source block to the outer
tor's body (KORU080 — pinned TODO in 115_063, needs grammar
disambiguation); delivery is file-based (`guide_table.txt` beside the
executable) and the production path is `SiteResult.appended` AST injection;
transform-side module resolution is verbatim-expr only; nothing yet renders
templates against live interpreter state — that is the pedagogy layer's
next layer, not this one's.

## Evolution — 2026-11-28: the runtime reports, the loop decides

The first consumer of the table was wrong by layer: `koru_std/bridge.guide.kz`
fired rows at dispatch time inside the runtime and appended the teaching to
the item's report — the executor secretly editing the conversation. Removed
in the agent-loop realignment: the bridge now only accrues transition keys
(`<tor>-><branch>`, `<tor>->wire-error`, plus the bare tor-level key) and
exposes them through `std/bridge:transitions` (440_064). The loop driving
the interpreter does the lookup, owns the dedup ledger, and decides what
enters context — because the loop is the only entity that owns the
transcript, and dedup against anything else is dedup against the wrong
truth. A failed dispatch never spells a bare `error` edge again; the
`*->error` misfire died with the rail. The table itself is unchanged —
dead data, served by key, exactly as this belief first claimed; what moved
is who asks.
