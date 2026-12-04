---
type: belief
id: frag-every-issuance-mints-its-own-binding
ts: 2026-12-04
provenance: Lars ruling 2026-11-29 (counter-always), landed as WIP on recwar/collapse-land; measured against 440_RESOURCE_BRIDGE suite 2026-12-04
---

# Every issuance mints its own binding — names narrate provenance, bare names are the only references (belief)

A dispatch result is an *issuance*, not a value. Each issuance gets its own
session binding, minted `verb_argvalue` from the invocation
(`get_reservation_details_XEHM4B`), and every re-invocation — even the
byte-identical re-fetch — takes the next number (`_2`, `_3`). Silent
shadowing is removed on purpose: no aliasing, no invisible leak, and the
number is provenance — the names narrate session history.

The reference side is the other half of the same law. A bare wire token
(`handle: open_a_txt`) is a *reference*: it resolves through the session
env to a `ref_id`, and custody (`assertHandlesHeld`) gates on that id —
content that merely copies the token bytes is not a capability. A quoted
string is literal content and can never satisfy a `<state>`/`<!state>`
phantom gate. Quoted handle spellings are dead by construction; the
refusal teaches the bare spelling ("In scope carrying <opened>: …").

What this retires: `r{N}` names for synthetic results (the counter now
serves residue and mint-fallbacks only), token-string handle passing
(`handle: "file_1"`), and same-entity silent shadowing. `__inv` signatures
ride bindings so tooling can still tell a re-fetch of one entity from a
genuine collision — the number is honesty, the signature is metadata.

Open question measured 2026-12-04: `.kz` host tests calling
`rt.run_event.handler` without `session_env` have no channel for
cross-run references — the migration must either wire a session env or
restructure into single-run chains. Which is canonical is undecided.
