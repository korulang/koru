# 690_STORE — the store's acceptance pins

**The pins are the spec.** What the store can hold and refuses is whatever
this cluster demonstrates. Prose elsewhere (code headers, design notes) is not
evidence. The projection is generated — do not hand-write a capability list:

    node scripts/generate-store-capability.mjs   # -> docs/store-capability.md

## Reading a pin

Each `690_NNN_*` directory is one canonical pin. The harness's marker
vocabulary decides its status, with this precedence (see
`scripts/save-snapshot.js`):

    BENCHMARK > TODO > SKIP > BROKEN > SUCCESS+FAILURE > SUCCESS > FAILURE

| marker | means |
|---|---|
| `SUCCESS` | the pin passes |
| `FAILURE` | expected to pass and did not — the only verdict that claims a regression |
| `BROKEN` | retired on purpose; the marker's first line is why |
| `TODO` | does not run yet (often an idea pin: designed, no spelling) |
| `SKIP`, `BENCHMARK` | not part of the pass count, by category |
| `MUST_ERROR` | the pin is a *refusal* — the store is expected to reject this at compile time |
| `NEEDS_RULING` | blocked on a decision, not on work — a queue, deliberately not a status |

`input.k`'s leading comment is the pin's own statement of intent. Read it
before concluding anything: several pins are design captures, and a
`BROKEN` reason often says the pin was *retired in favour of a different
surface* rather than that the capability is missing.

## The mistake this README exists to prevent

A `koru_std/store.kz` header once carried a hand-maintained "STILL WALLED"
list. Every item on it was pinned green for months while the header still said
walled, and a reader took it for the state of the subsystem. That is why:

- capability lives in the generated projection, never in prose;
- a non-green pin is read through its marker, never through its name;
- "not green" ≠ "cannot". `690_388` (mixed-type singleton) is a failure that
  designs a future capability; `690_049` (mixed *container*) is green — the
  difference is in the pin, not in the word "mixed".

## Frontier

Capability grows by ordinal; the highest-numbered pin is the newest claim.
`DESIGN.md` is the historical design record (delete-when-pinned) — useful for
intent, never for capability.
