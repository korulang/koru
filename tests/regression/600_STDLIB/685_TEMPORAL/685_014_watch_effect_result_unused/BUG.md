# BUG: watch body calling an effect-only flow emits an unused `__koru_result`

## Status
**OPEN** — compiler defect in `src/` (out of bounds for the temporal
legs; reported to the arbiter defect queue). Remove `BROKEN` when fixed.

## Symptom
A `std/store:watch` arm whose terminal step calls a flow that produces
no consumed result emits:

```zig
// output_emitted.zig (generated watch body, __store_peek_transport)
const __koru_result = main_module.crossing_event.handler(&.{ .current = ... });
// error: unused local constant — no terminal arm consumes the result
```

Measured on this tree 2026-12-28 (temporal-easing worktree, commit
9fabf8c8c+): `output_emitted.zig:527:19: error: unused local constant`.
The doc cited `output_emitted.zig:602`; the site moved, the defect is
the same — the watch-body emitter binds every called flow's result to
`__koru_result` even when no continuation consumes it. Suspects named
in docs/temporal.md: the discard check at `src/visitor_emitter.zig:4361`
and terminal selection at `src/visitor_emitter.zig:4408`.

## Repro
`input.k` — ported verbatim from
`../koru-rive/probes/temporal/tests/watch-effect/input.k`.

Expected output once fixed (per docs/temporal.md):

```
marker 50
after
```

(`crossing` calls `marker` only at `current >= 50`; writes are 49 then
50, so exactly one marker fires.)

## Companion pin
`685_013_watch_result_consumed_terminal` is the same emission path with
a terminal arm that DOES consume the result (`const c = __koru_result`)
— green today, proving the defect is the unused binding, not the
watch→flow call itself.
