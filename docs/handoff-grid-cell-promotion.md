# Handoff — static-extent grid-cell register promotion (probe leg)

Commission: t102, XU loss-cell decomposition → promotion. Ruling: **probe
first, fusion second** — prove whether inlining trivial-tor handlers lets
LLVM promote grid state to registers before designing pipeline fusion.

## Measured decomposition (done, banked)

- Suite: `/Users/larsde/src/koru-benchmarks/suites/xu-crosslang/`
- Board: `/tmp/bench_board2.txt` — montecarlo koru 31.2 vs clang 12.4 (2.5x,
  biggest delta); rust 49.0 (koru wins). sor 15.1/12.5, sieve 8.5/7.3,
  toml 23.0/16.4, utf8 30.0/28.9.
- **Bounds-check elision is a red herring**: variant with `[unsafe(bounds)]`
  on all 9 montecarlo `std/grid:new` → hyperfine -N min-runs 8: 31.1ms →
  28.7ms = **-7.8% only**. The trap edge is minor here.
- The gap is the **state model**: grid instances emit as module-level
  `var __koru_grid_<name>: __KoruGridT_<name> = .{}` globals
  (`koru_std/grid.new.kz` ~line 330), column arrays `[SIZE]ty` +
  `__koru_at` checked accessor. Every tor step is a handler-call
  boundary; LLVM cannot keep globals in registers across non-inlined
  calls, and dynamic indices force the arrays to stay memory anyway.

## What already exists (do not rebuild)

- **Scalar shim** — `use_scalar_shim = !has_effect and
  isScalarValueFields(event.input.fields)` lowers pure-scalar value
  tors to `pub inline fn handler` + `__koru_handler_impl` with
  register-passing scalar params:
  - `src/visitor_emitter.zig` ~line 3101–3131
  - `src/emitter_helpers.zig` ~line 17020–17050 (mirror site)
  The montecarlo tors (`idv`, `ifnd1`, `ifs1-3`, `ret0`, `idf`) are
  pure-scalar — they should already get this. VERIFY in emitted Zig
  before assuming.
- **Tail self-continuation → while lowering** — immediately after the
  shim site in `visitor_emitter.zig` (~3135+): a tor whose impl
  re-enters its own tor in tail position lowers to `while (true)`
  over `var` bindings. `mc` is exactly this shape — check whether it
  fires for the 5M-iteration recursion.
- `src/recurrence_collapse.zig` — WAY-TWO closed-form recurrence
  solver, unrelated (algorithmic collapse, not state promotion).

## The refined hypothesis (probe target)

Size-1 grids are the RNG/loop state (`J0 J1 JS II JJ KD UNDER IT SP` —
all `size: 1`). They emit as `[1]ty` arrays inside the global struct.
Two candidate cheap fixes, in order:

1. **Size-1 grid → scalar emission**: `grid.new` with `size: 1` (or
   comptime-proven single index) emits `var __koru_grid_X_v0: ty`
   scalars instead of `[1]ty` arrays. Then `__koru_at` becomes
   identity-ish. Contained change in `koru_std/grid.new.kz` +
   `grid.stored`/`grid.read` accessor sites. If handlers inline
   (scalar shim) and `mc` while-lowers, LLVM mem2reg can promote
   non-escaping scalar globals to registers inside the loop body.
2. **Verify the shim+while actually fire** for the bench tors before
   any emit change — dump emitted Zig for montecarlo and check:
   `pub inline fn handler` present? `while (true)` loop present?
   Grid accesses still `__koru_grid_M.v[__koru_at(...)]`?

## How to get the emitted program Zig

`koruc <case>.k` (no `build`) emits compiler-side zig only. The
program Zig is internal to `koruc build`. Options: add a debug env
hook, or read the generated `output_emitted.zig` the backend produces
(the bench binary's zig lives in the build temp dir — check
`/tmp/xu_emit/` artifacts or add `SPIKE3`-style env print in the
emitter). Fastest: `strings /tmp/xu_mc | grep -c "index out of
range"` confirms checks present; for shape, compile a MINIMAL .k
repro (one size-1 grid + one tor write/read) and inspect whatever
zig artifact the build leaves.

## Measurement protocol (banked)

```
cd /tmp
hyperfine -N --warmup 2 --min-runs 8 ./xu_mc ./xu_mc_variant
```

- Baseline binary: `/tmp/xu_mc` (built from unmodified case .k).
- Variant build: `koruc build <variant>.k -O ReleaseFast -o /tmp/xu_var`
  (~60-90s per build — metacircular).
- Bench cases: `koru-benchmarks/suites/xu-crosslang/koru/<case>/<case>.k`.
- Variants live in `/tmp/xu_var/` (mc_unsafe.k = [unsafe(bounds)] probe,
already built → `/tmp/xu_mc_unsafe`).

## Guards

- `pgrep -fl "run_regression|zig build"` before EVERY src//koru_std
  touch or koruc build — other lanes' builds resolve modules through
  `/usr/local/lib/koru/src` symlink. Currently clean.
- Branch: work on `recwar/collapse-land` or a dedicated branch —
  NEVER master. Commit per-leg.
- Commit hooks require `## World Model` (`Signal:`/`Signals:
  acknowledged-none`) + `## Membrane` (`Evolution:`) sections.
- Consumer-side .k edits (bench variants) are diagnostics only —
  fixes land in koru per mantra.

## Per-cell board context (for measuring the fix)

| cell | koru | clang | rust | note |
|---|---|---|---|---|
| scimark_montecarlo | 31.2 | 12.4 | 49.0 | primary target, +18.8 delta |
| scimark_sor | 15.1 | 12.5 | 16.0 | same state model, G[10000] mem-bound |
| sieve_primes | 8.5 | 7.3 | 11.1 | cheap leg: index hoist p*p+t*p |
| toml_config_parse | 23.0 | 16.4 | 17.6 | per-char tor dispatch |
| utf8_text_norm | 30.0 | 28.9 | 26.9 | near ceiling already |

## Verification results (2026-12-06, emitted Zig inspected)

Program Zig lands at `<build-dir>/output_emitted.zig` (43380 bytes for
montecarlo; `backend_output_emitted.zig` is the compiler, NOT the
program). All three mechanisms CONFIRMED firing:

- `pub inline fn handler` ×26 — scalar shim active on all pure-scalar
  tors AND the generated `__grid_write_L*` events.
- `__koru_self_loop: while (true)` — tail-lowering fired for `initf`
  and `mc` (the 5M-iteration recursion IS a while loop over var
  bindings, not calls).
- Grid access shape: `(&main_module.__koru_grid_J0.v)[
  main_module.__KoruGridT_J0.__koru_at(0)]` — global struct → `.v`
  `[1]i64` array → accessor → memory load/store. Fully inlined, these
  remain global memory ops; LLVM promotes only if the global's address
  never escapes AND mem2reg fires inside the loop body.

OPEN: whether LLVM actually promotes the size-1 cells post-inline
(disassemble hot loop or just try the emission change). The dynamic-
index `M[17]` accesses can't promote regardless — they're genuine
memory but L1-hot.

NEXT PROBE (unchanged): size-1 `std/grid:new` → scalar emission in
`koru_std/grid.new.kz` + accessor sites (grid.stored/read/idx/for/
sweep/walk/cursor/slice — ~8 transform files emit the
`(&__koru_grid_X.v)[__koru_at(i)]` shape). Then rebuild + hyperfine.
