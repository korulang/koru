---
name: inbox
description: Capture-and-triage pipeline for ideas, instructions, and rambling — thoughts land as stream blobs at near-zero cost, a scheduled quarantine pass dispositions them (claim/fuse/defer/reject + route/relates), survivors become residue claims (obligations), and claims discharge only through evidence-typed terminals. Fire when capturing an idea for later, ingesting a transcript/ramble/clip, running or being asked to run triage, checking claim census, or when work should be postponed without being lost. The corpus lives at ~/src/inbox — this skill is the contract, the corpus is the ledger.
---

# inbox — thoughts → stream → quarantine → residue → actionable

The failure this fixes: execute-or-lose. Ideas surface and the only honest
options become build-now or evaporate at session end — capture and execution
fused into one attention budget. The inbox adds the missing third state:
**obligated** — captured, counted, owned, dischargeable later, never losable.

Design note: `koru/docs/inbox/2026-12-06-the-inbox.md` (the why).
Schema + file format: `~/src/inbox/README.md` (the what).
Census: `~/src/inbox/census.py` (the count — already in SessionStart hooks).

## The four stages = four directories

- `stream/` — raw blobs. Paste a transcript, drop a file, point at a URL.
  Near-zero cost, most evaporates BY DESIGN. Blobs owe visibility
  (depth+age on census), not triage. Past-window blobs get a counted
  `expired` disposition — visible death, never silent deletion.
- `quarantine/` — disposition records, append-only. The triage product is
  dispositions, not work.
- `residue/` — open claims. Obligation-carrying prose. Counted, aging.
- `actionable/` — discharged claims. Terminal records, append-only.

## Intake — cost ~zero or it won't happen

One line: write a blob JSON into `stream/` with `source` provenance
(system, ref, session). No structure required beyond the v1 envelope
(`v`/`id`/`stage`/`kind`/`created`). If capture costs attention, it loses
to the note app — that is the whole point of the fast lane.

## Quarantine — a ritual with a budget, not a mood

Triage is a scheduled pass (candidate: ADD gardener phase), time-boxed,
output-contract-bound: every blob in scope gets a disposition record or
the pass didn't happen. Per fragment, exactly one verdict:

- `claim` — mint a residue claim (obligation attaches HERE, at promotion)
- `fuse` — merge into an existing claim (`relates` links it)
- `defer` — not now: reason + revisit condition REQUIRED
- `reject` — duplicate/stale/wrong: reason REQUIRED
- `expired` — past window

Every disposition carries `route` (which project/repo) and `relates`
(which live claims/work). An item is triaged when it has a home AND a
neighborhood — not merely when judged viable. Umbrella discipline: legs
of one workstream FUSE into a family claim; don't mint 30 claims for 30
legs of the same campaign.

## Residue claims — the obligation layer

`claim_kind`: `idea` (beliefs: pin/fuse/reject terminals) or `instruction`
(work: commissioned/done/dropped terminals). `state`: open | measured |
deferred. Deferred claims stay open but marked — counted, aging,
revisitable. Prose is payload; the obligation is the spine.

## Discharge — evidence-typed only

Claims move `residue/` → `actionable/` with `discharge` set:
`{"verdict": ..., "evidence": "<path|id|sha>", "at": "<ISO>"}`.

- `pin` — a real green artifact exists (test, benchmark, commit). The
  evidence must be verifiable, not asserted.
- `fuse`/`reject` — recorded with reason; rejection is counted, never
  silent.
- Instructions: `commissioned` | `done` | `dropped`.

An instruction claim is DONE when its demand is satisfied — including
"already fixed upstream": verify against the current tree before assuming
work remains (the stale-open sweep exists because fixes land before
queue items update).

## Design-for-use rules — existence is not usage

- Intake ~zero cost. Triage is budgeted ritual, never unbounded.
- Census surfaces automatically (SessionStart hook). If the count isn't
  visible, the corpus doesn't exist.
- Discharge hooks existing ceremonies — tests, challenges, commits,
  membrane concepts — never a new "claim review meeting".
- Known failure to design against: build it, forget it exists, Evernote
  happens again — natively. The census-in-session-start rule is the
  mitigation; everything else is secondary.

## Boundaries

- Agent-generated claims only — hand-typed residue is suspect.
- The corpus is substrate-agnostic; Koru obligations are the proven
  enforcement pattern where the home project is Koru, not a requirement
  everywhere.
- Claims route to projects; they do not live inside any test suite. The
  suite consumes DISCHARGED claims only — it never holds open ones.
