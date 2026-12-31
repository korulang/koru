# REPORT — eval-quota scout (READ-ONLY)

Branch `scout/eval-quota` off main. Two consumer-facing compiler walls
classified: the comptime call/quota wall (~4466-call KSIR board) and the
KORU104 expression-admission wall (baked gradient-stop tables). Both were
reproduced or traced to source this session; probes ran in `/tmp`, no repo
sources touched.

## Verdicts

| # | wall | verdict |
|---|------|---------|
| 1 | comptime call/quota (~4466 calls) | **DEFECT** — koruc's own quota mitigation covers handler bodies but not the `flowN` functions where top-level `~` call chains land. The underlying ceiling is Zig's documented comptime branch quota (a LIMIT at host level); koruc's *handling* of it is an incomplete-coverage defect. |
| 2 | KORU104 (calls are not expressions) | **LIMIT** — deliberate, documented, suite-pinned language wall. The consumer workaround (baked stop tables / fused procs / explicit binds) is the intended spelling. One adjacent **DEFECT** already ledgered: KORU104 diagnostics misattribute lines (toolchain-gaps #45). |

---

## 1. Comptime call/quota — DEFECT (incomplete mitigation coverage)

### What the wall actually is

There is **no koruc-imposed call-count limit**. The ceiling consumers hit is
**Zig 0.15.2's comptime eval branch quota** — default 1000 backwards
branches — fired during semantic analysis of `pub inline fn` handler calls
in the emitted program. Reproduced this session in pure Zig, no Koru
involved (`/tmp/quota-probe/pure3000.zig`):

```zig
pub fn flow0() void {
    _ = S.handler(&.{ .i = 0 });   // x3000, one per line
    ...
}
pub fn main() void { flow0(); }
```

fails at exactly call site #1000:

```
error: evaluation exceeded 1000 backwards branches
note: use @setEvalBranchQuota() to raise the branch limit from 1000
referenced by: main
```

Each `inline fn` call site consumes ~1 branch of the *enclosing* function's
quota; the callee's own `@setEvalBranchQuota` does not help the caller
(verified: removing the callee bump changes nothing; adding the bump to
`flow0` compiles 3000 calls clean).

### Where koruc already knows about this wall — and where it stops

`src/visitor_emitter.zig:3279-3284` emits `@setEvalBranchQuota(100_000_000);`
as the first statement of every `__koru_handler_impl` (event/tor bodies),
with a comment naming exactly this failure ("straight-line flow … can
inline thousands of sequential handler calls … exceeds Zig's default
1000-backwards-branches comptime quota"). Landed in commit `f09c78d73`
("compiler: survive deep straight-line renderers"), validated at N=5000
*inside a handler body*.

**The gap:** `pub fn flowN()` — emitted for top-level `~` statements and
flow bodies (`visitor_emitter.zig` ~line 1876, `emitFlow` path) — gets **no
bump**. Reproduced end-to-end with `~/src/koru/zig-out/bin/koruc`:

- `/tmp/quota-probe/chain3000.kz` — 3000 `step(i: N)` calls as one top-level
  `~` chain → emitted into `pub fn flow0()` → **fails at call #1000** with
  the raw Zig error above (`output_emitted.zig:2514`).
- `/tmp/quota-probe/inflow2.kz` — the *identical* 3000 calls inside
  `~runner = …` (a tor body) → emitted into `runner_event`'s
  `__koru_handler_impl`, which carries the 100M bump → **compiles**.
- `/tmp/quota-probe/pureC.zig` — the same 3000 calls chunked across 15 fns
  × 200 with no bumps anywhere → **compiles** (this is exactly the consumer
  workaround, verified sound at the Zig level).

### Consumer receipts (all consistent with the mechanism)

- `koru-rive-perftip/tools/ksir_replay.py:1288-1294` — chunks emitted
  top-level `~` chains at 200 calls/caller: *"One |> chain is a single
  comptime evaluation — large scenes exceed the 1000-backwards-branch
  quota (feather_render_test's Animation board: 4466 calls)."* Commit
  `555dbe1`, byte-identical verified.
- `probes/rive-temporal/check.py:423-452` (`replay_samples`) — chunks `.k`
  caller chains at 150: *"Zig's comptime branch quota caps one caller near
  ~500 chained handlers."* Landed in `5ac0f952f` (2026-12-31), i.e. **after**
  the f09c78d73 bump — confirming the bump does not cover this path. The
  ~500-vs-1000 ratio is consistent with `.k` flows emitting ~2 Zig-level
  inline units per Koru call (error-union dispatch + handler call).
- `REPORT-rive-hsm.md:568-590` and `docs/rive-import-arc-summary.md:65`
  record the same ceiling as a "hard ceiling on chained handler callers."

### Why DEFECT, not LIMIT

The ceiling itself is Zig's documented quota — a LIMIT at the host level,
and raisable by design. But koruc has already decided this wall should not
bind generated code: it emits a 100M raise in handler bodies. The identical
call-chain shape succeeds or fails purely on *which emitted function* the
chain lands in — `__koru_handler_impl` (covered) vs `flowN` (not covered) —
with no documentation naming the ~1000-call top-level `~` ceiling and a raw
Zig diagnostic as the only signal. That asymmetry is an implementation gap
in an existing, deliberate mitigation, not a designed language limit. The
consumer chunking workaround is correct and byte-identical, but per repo
doctrine it is routing around a `koruc` defect: the fix is emitting the
same `@setEvalBranchQuota` into `flowN`/`comptime_flow` bodies (or into
`emitFlow`'s prologue), which is a one-line emitter change mirroring
`visitor_emitter.zig:3284`.

Minimal deciding experiment (already run, for the record):
`/tmp/quota-probe/{chain3000,inflow2,chunked}.kz` + `pure{3000,A,B,C}.zig`
— results tabulated above.

---

## 2. KORU104 — LIMIT (documented, suite-pinned language wall)

### What it is

`src/errors.zig:98`: *"Call inside an expression — calls are not
expressions; use tor chaining (bind the result first)."* Emitted from
`src/flow_checker.zig` `reportCallInExpression` (~line 455), invoked via
`checkExpressionPurity`/`checkNodeExpressionPurity` in **frontend mode
only** — the single choke point covering every expression-carrying
position: invocation args (incl. `if` conditions and `for` bounds), `when`
clauses, produce (`->`) bodies, branch-constructor and captured fields,
label-jump args, body-position expressions, and field defaults
(`flow_checker.zig:437-453` documents this exhaustively).

The rationale is stated in-source: an expression admits atoms, operators,
and builtins — never a call — because *"every analysis treats expressions
as opaque effect-free computation, so a call hiding inside one is
invisible to all of them"* (purity, obligation accounting, lifetime
proofs). Composition is explicit binds: `tor(args): x |> …`.

### It is pinned as intended

26 regression files reference KORU104 — 20 under
`tests/regression/320_CONTROL_FLOW/` alone (`320_127_nested_call_argument`,
`320_128_call_in_if_condition`, `320_129_call_in_produce_expression`,
`320_130_call_in_captured_field`, `320_131_call_in_for_bound`,
`320_192_switch_guard_call_refused`, `320_195/196` for-bound cases, …),
plus parser/phantom-type pins. These are `MUST_ERROR`/`EXPECT CONTAINS
error[KORU104]` tests — the refusal is the spec.

### Consumer receipts — the workaround is the intended spelling

- `koru-rive-perftip/tools/ksir_replay.py:517-520` (`grad_consts`
  docstring): *"Calls are not expressions in Koru source (KORU104), so the
  frontend's `__gstop_N(s, anim)` call shape cannot be spelled here; the
  table index is the legal equivalent."* The baked `[rows][5n]f64` gradient
  -stop table is a deliberate, documented lowering — not a hack around a
  bug.
- `friction/tangible-cushion.md` / `friction/backlog-tangible-cushion.md`:
  repeated KORU104 hits on nested calls in argument position; the recorded
  fix is always "bind the result first" (`tor(): capture` bindings).
- `REPORT-vm-static.md`: pend flags bind via per-state `pass{s}` wrappers
  for the same reason. `REPORT-rive-hsm.md`: eased color channels needed
  fused transform+lerp procs because Koru rejects calls nested in argument
  position.

### Adjacent defect (already ledgered — not part of this verdict)

`docs/toolchain-gaps.md` item **#45**: KORU104 "nested call in produce"
**misattributes the line** — real causes were callee declaration order
(forward refs surface as KORU040 "unknown tor" at backend or a misleading
KORU104 at an unrelated earlier line) and a mid-chain `-> 0` terminating
the produce expression and orphaning following `|>` steps. Ledger asks:
frontend tor-ref pre-pass / KORU040 at the call-site line, plus a lint for
`-> 0` followed by `|>`. So: the **wall is LIMIT**; the **diagnostics
around it carry a known DEFECT** (filed, unfixed).

---

## Files / commits cited

- `src/visitor_emitter.zig:3279-3284` — `@setEvalBranchQuota(100_000_000)`
  in `__koru_handler_impl`; `~1876` — `pub fn flowN()` with no bump.
- `src/flow_checker.zig:437-465` — KORU104 choke point + message.
- `src/errors.zig:98` — KORU104 definition.
- `docs/toolchain-gaps.md` #45, #46, #47 — diagnostic/scalability ledger.
- `f09c78d73` — quota-bump commit (handler bodies only).
- `5ac0f952f`, `555dbe1` (koru-rive-perftip) — consumer chunking workarounds.
- `/tmp/quota-probe/` — this session's repro suite (pure Zig + `.kz`).
