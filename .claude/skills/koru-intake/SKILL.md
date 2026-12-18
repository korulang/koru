---
name: koru-intake
description: Run the consumer-friction intake pipe — verify a reported gap against the tree, file it in docs/toolchain-gaps.md with a verification level and lifecycle status, triage the ledger, and commission repro-shaped items to subagents. Use when a consumer session (koru-libs package, example, demo, external report) surfaces toolchain friction or a capability gap, when triaging docs/toolchain-gaps.md, or when deciding what to commission next. The ledger is the deliverable; a report is not a fix.
---

# Koru intake — report → verify → file → triage → commission

The pipe that turned three consumer sessions into gaps 16–31 in two days.
It is a protocol, not automation: the judgment calls (verify before filing,
mark the level, pick the lifecycle) are the work.

## The surfaces

- `docs/inbox/` — full consumer reports land here, dated
  (`YYYY-MM-DD-<source>.md`). The report is the receipt; the ledger item
  is the distillation.
- `docs/toolchain-gaps.md` — the ACTIVE ledger. Fresh items only; stale
  unactioned entries move to `docs/toolchain-gaps-archive.md`.
- `docs/toolchain-gaps-archive.md` — pre-window intake, preserved. Numbers
  stay stable across the split so citations ("gaps 21–25") still resolve.
- `friction/` — the MEASURED side: recorded `koruc` refusals mined from
  session journals. Complementary, not a substitute — friction tells you
  which diagnostics consumers hit most; intake tells you which capabilities
  are missing. High teach-miss diagnostics are a natural feed for
  conventions-note cells.

## Filing protocol

1. **Report lands** in `docs/inbox/` (or arrives as a session message —
   file it there anyway if it's more than a paragraph).
2. **Verify each claim in-tree THIS session.** Per AGENTS.md: blocker
   (compiled, refused — quote the diagnostic), not-a-blocker (compiled,
   or a passing test is the join), or unmeasured (not compiled — say so).
   Never file a claim at face value; the report measured a tree that has
   moved.
3. **File the item** in `toolchain-gaps.md`:

   ```
   ## N. <title> (<consumer/source>)

   <what was hit, why it mattered, what the fix probably is>
   Verification: <blocker|not-a-blocker|unmeasured> — <evidence>
   Status: filed | verified | repro-pinned | fixed | ruling-needed | not-a-blocker
   ```

4. **Numbering: next = max+1, and CHECK FOR PARALLEL WRITERS FIRST.**
   `git log --oneline -5 -- docs/toolchain-gaps.md` and `git status`
   before appending — consumers and the user both append items, and
   duplicate `## N` collisions happened twice in one day. If a collision
   lands anyway, merge evidence into the existing item and renumber the
   newcomer to max+1; never leave two items with one number.
5. **Lifecycle is honest, not aspirational.** `fixed` means committed
   with a pin; `ruling-needed` means it's Lars's design call (mark what
   the options are); `repro-pinned` means the failing shape is written
   down well enough to compile away.

## Archive rule

Items not actioned within ~24h of filing move to
`toolchain-gaps-archive.md` — the ledger is a current-work surface, not a
museum. Git history preserves everything regardless; the archive exists
so the active doc stays scannable. When archiving, promote any `###`
children to `##` and keep the header's provenance note.

## Triage — what gets commissioned

Sort the ledger by leverage, not recency:

- **Subagent-shaped** — a repro spec exists and ONE compile/run decides
  the verdict (true-vs-false positive, measured-vs-claimed). Examples:
  gap 26 (`=> err` obligated payload → KORU030), gap 31 (`flowIsFlatEligible`
  read → size of the recursion fix). These go to `subagent_general`
  (needs exec for koruc) or `subagent_explore` (read-only tracing).
- **Ruling-needed** — design calls only Lars can make. Park them visibly;
  do not let them masquerade as bugs. Current: 20 (string equality in
  `when`), 25 (`[]u8` vs `string` asymmetry), 30 (scoped spelling vs
  escape analysis).
- **Conventions-note cells** — proven-works trivia that saves the NEXT
  consumer a probe compile (item 29's list, item 18's cells). Cheap,
  batch them into the conventions doc when it gets written.
- **Fix-shaped** — mechanism located, blast radius known (gap 1's
  translator was this shape). These are real work sessions, not
  subagent tasks, unless the spec is already pinned.

## Commissioning a subagent

Front-load everything — subagents are stateless:

- The item text verbatim + where it lives in the ledger
- The repro spec if one exists (gap 26 has a worked example in the item)
- The compile command: `./run_regression.sh <filter>` for suite pins,
  `zig-out/bin/koruc <file>` or `koru run` for scratch repros
- The verdict wanted, stated as an observation ("does KORU030 fire on
  the `=> err` arm only, or all arms?") not a task ("fix it")
- The constraint: report findings, do NOT fix — fixes need the full
  session context (hooks, wall discipline, membrane)
- **The return channel — REQUIRED, and framed as turn-end discipline.**
  A finished agent's report dies in its scrollback unless you scrape
  `hc read` (lossy — "[hc] incomplete: older output may be missing"),
  and agents end their TURN — they do not autonomously continue. A
  commission that only says "when done, report" loses every agent that
  stops early, blocks, or exhausts steps. The prompt must say:
  *"Whenever your turn ends for ANY reason — done, blocked, or out of
  steps — FIRST write your report to `<abs path>` (e.g.
  `/tmp/<name>-report.md`), then run `hc send <parent-addr>
  'VERDICT: <one line>'`. If blocked, the verdict says BLOCKED: <why>."*
  Give the agent its parent address (the `parent` field in `hc ls`).
  File-first, ping-second: the file is the durable report, the
  `hc send` is the doorbell — `hc wait --children any` on the parent
  side catches it as news (reason `message`). The parent should ALSO
  poll: `hc wait <child>` blocks until it stops working; never assume
  a silent child is still running.

While a subagent runs, do NOT edit `src/` or `koru_std/` — its compiles
resolve against the live tree (CLAUDE.md suite rule applies to agents
too).

## What this pipe is not

- Not a bug tracker — items without a consumer cost or a measured
  session-time loss don't belong.
- Not a promise — `unmeasured` items are honest filings, not claims.
- Not auto-commissioned — triage is a judgment call; the skill encodes
  the protocol, the session makes the call.
