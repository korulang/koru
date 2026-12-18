---
challenge: language-call
kind: generator
status: standing
yields: one language-change proposal — a measured gap, a minimal repro, a spelling, and the ruling question — appended to the call catalog
catalog: language-call/
family: language
created: 2026-11-23
---

*Walker context — the recurrence that earned this generator. Measured
2026-11-23 against `main @ 3b837c2ed`:*

*The surface is quiet on the additive axis. The last genuinely new spellings
landed mid-August — `@"path"` file-source closures (2026-08-20), `: name`
source-block binds (2026-08-18), inline identity branches (2026-08-12). Since
then the parser commits are almost entirely refusals and hardening; the
semantic additions that did land (`@class` grammar, `.kmd`, `?Source`,
`Name[params]`, comments-as-items) arrived inside other work, not as language
evolution sessions. The suite still grows — 51 test files added in November
through the 23rd, 239 in October — but growth is now proof-carrying, not
surface-carrying.*

*The ecology explains why. Of 32 briefs in `challenges/`, ~28 are `kind:
frame` — convergent work that drains into fixes, pins, and censuses. The two
catalog generators (`800_CHALLENGES`, `820_DEMONSTRATIONS`) produce
*programs*, and their catalogs are programs. **Nothing in the ecology
produces language-change proposals.** Design work happens episodically: a
consumer trips, files a gap in `docs/toolchain-gaps.md`, a session writes a
ruling question into `docs/parked-rulings.md` or `docs/inbox/`, and it waits
for Lars's attention. There is a live queue right now — the 2026-11-17
design-calls response has R1–R3 ruled, O1 open, C1–C3 commissioned — and it
only refills when someone bleeds.*

*The instruments for finding the next calls already exist and were sitting
unread: the friction corpus (rescanned this session — 8,951 diagnostics,
top systemic families are teaching-friction, not expressiveness walls, which
is itself a finding), `docs/toolchain-gaps.md` (30 consumer-reported gaps,
2026-11-16), `docs/AMBITIONS.md` (A1 host-realization, A2 host floor). What
does not exist is a standing generator that converts measured signal into
divergent, catalog-shaped proposals at replay speed. This is that generator.*

*The honest prior: the language may be near done for current demands — or it
may have a shelf of unpriced calls nobody has written down. Both readings are
live. The catalog decides which.*

---

## The brief (sealed — you are the contestant)

**Write one language-change proposal. Append it to the catalog.**

A proposal is not a feature request and not a bug report. It is a *call* —
the repo's own word for a design decision that needs a ruling
(`docs/parked-rulings.md`, `docs/inbox/2026-11-17-design-calls-response.md`).
Each catalog entry carries five parts, in this order:

1. **The measured gap.** Where the signal comes from, with numbers:
   - `python3 friction/friction.py hist --without org:COCPORN,repo:ogun` and
     `lookup <CODE>` — a refusal family whose cost is *program shape*, not
     spelling. The teach-miss axis sorts it: high frequency + zero teach-miss
     means the rule is fought but understood — DESIGN territory.
   - `docs/toolchain-gaps.md` — consumer-reported gaps, each already carrying
     a repro description and a fix direction.
   - `docs/parked-rulings.md` open calls, `docs/inbox/` design docs,
     `docs/AMBITIONS.md` rows.
   - Or your own: write the program you actually wanted to write, hit the
     wall, and measure it. This is the strongest source — it is the only one
     that finds gaps no instrument was watching for.
2. **The minimal repro.** A `.kz`/`.k` file, committed inside your catalog
   entry's directory, that demonstrates the gap against the **current**
   tree. Compile it this session. Three verdicts, quoted: **blocker** (it
   refuses — paste the diagnostic), **not a blocker** (it compiles — your
   gap claim is dead, pick another), **unmeasured** (you did not compile —
   stop, the proposal is void). If the gap only shows as a *workaround*, the
   repro is the workaround-shaped program plus a note naming what it had to
   become.
3. **The proposal.** The spelling or semantic change, stated precisely
   enough to pin: what the author writes, what the compiler does, what it
   costs, what it replaces or narrows. If you cannot state it that tight,
   the idea is not ready — tighten it or drop it.
4. **The ruling question.** The decision Lars actually has to make, with
   the stakes named. You do not answer it. A proposal that answers its own
   ruling question has confused the contestant with the walker.
5. **The catalog check.** Read `language-call/` before you write. Your
   entry must not restate an existing one — extend it, contradict it with
   evidence, or go somewhere else. Variance across entries is the metric;
   a catalog of five reworded copies of "blank lines in chains" is a failed
   replay even if each entry is well-argined.

## Done-gates (self-checkable)

- The repro artifact exists in the entry directory and its verdict was
  measured this session, not inherited from a transcript or a doc.
- The proposal names its measured source — corpus rows, a gap-report line
  number, a parked call, or "found by writing X."
- The entry ends in a question, not an answer.
- The append cost zero integration work — a directory under
  `challenges/language-call/`, one file, no registry edits.

## What this challenge is not

- **Not a bug hunt.** A compiler factually wrong is `024_the_tightening` or
  `028_the_friction_corpus`'s BUG bucket. If your gap is "the compiler does
  the wrong thing," that is a pin and a fix, not a call. Calls are for "the
  compiler does the *right* thing and the language still loses."
- **Not a backlog.** Entries are not promises; most will never be ruled on.
  The catalog is the long-running artifact — individual entries are one
  slice through it, and a refuted proposal that says *why* it died is still
  a catalog entry (it prevents the next replay from re-proposing it).
- **Not answered here.** The taste-gate is Lars's ruling. Your job ends at
  a well-formed call with evidence; his job starts there.

## The ecosystem this feeds

Surviving entries get copied — by the walker, on a walk day — into
`docs/parked-rulings.md` as numbered calls, or commissioned directly when a
ruling is cheap. The catalog is upstream of the ruling queue; it exists so
the queue is stocked with divergent, evidence-backed candidates instead of
whatever the last consumer happened to hit.
