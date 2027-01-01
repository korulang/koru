# VOCABULARY — std/track naming decisions

Runtime keyframe tracks, pinned by `tests/regression/600_STDLIB/685_TEMPORAL/685_023`–`685_036`.
Semantics are cpp-exact ports of the Rive receipts
(`rive-cpp`: `keyed_property.cpp`, `linear_animation_instance.cpp`,
`cubic_interpolator_solver.cpp`, `elastic_ease.cpp`,
`elastic_interpolator.cpp`), carried in f64 end to end. The Zig
reference that generated every expected value lives at
`/tmp/track_ref.zig` (session scratch — the pins themselves are the
durable artifact).

## Module

`std/track` — sibling of `std/tracker`, not a replacement. `tracker`
compiles declared ms-key tables into sample flows at comptime;
`track` is the runtime, data-built, caller-clocked counterpart. Same
family vocabulary where the concepts match (`key`, ease names,
advance/crossing semantics); different spine (a heap handle with an
obligation, not a comptime table).

## Surface

| Spelling | Kind | Notes |
|---|---|---|
| `new()` | `| track / | err` | heap-boxed `*Track`, `new`-issues-obligation shape copied from `std/map` |
| `key(tr, t, value, ease)` | void, borrow | sorted insert, stable on equal `t`; ease governs the segment STARTING at this key (cpp: the from-key owns the segment curve) |
| `clock(tr, loop, speed, direction)` | void, borrow | the whole transport in one call — cpp keeps these as separate advance inputs; one setter keeps re-clocking honest |
| `domain(tr, lo, hi)` | `| set / | err` | explicit work-area extent; absent it, extent = key span |
| `at(tr, t)` | `| value / | empty / | scripted` | pure function of caller `t` — no hidden clock state |
| `crossings(tr, prev, curr)` | `! window / | done` | `map.each`-shaped effect iterator over (from,to] fire windows |
| `free(tr)` | consume | discharges the obligation |

## Ease vocabulary (first-class `Ease` union value)

Constructors return values; `key` stores one per key.

- `ease-hold`, `ease-linear` — cpp `HoldEase` / linear
- `ease-cubic-bezier(x1,y1,x2,y2)` — css-style: solve x-spline, eval y-basis, lerp in value space (cpp `CubicEaseInterpolator`)
- `ease-cubic-value(x1,y1,x2,y2)` — same x-solve, power-basis in VALUE units (cpp `CubicValueInterpolator`)
- `ease-elastic(amplitude, period, easing)` + `easing-in/out/in-out` — cpp `ElasticInterpolator`
- `ease-scripted` — Koru has no runtime closures, so `at` cannot run a consumer curve internally. Instead it surfaces `| scripted {from,to,factor}` and the consumer applies its own transform (test 685_028 shows the hook with a named `quad` tor). This is the honest shape for cpp's scripted interpolator kind.

## Clock vocabulary

- `one-shot()`, `loop()`, `ping-pong()` → `LoopMode` (cpp `Loop::oneShot/loop/pingPong`)
- `forward()`, `reverse()` → `DirMode` (cpp `speedMultiplier` sign)
- `speed` is a plain `f64` multiplier on caller `t`

## Deliberate deviations from cpp (documented, pinned)

- **Ping-pong crossings** collapse to one closed `[min,max]` window per
  span (685_035) — cpp emits per-leg reports; the collapse is a
  documented over-approximation, not an accident.
- **Loop-wrap forward crossings** emit cpp's literal double report:
  the overshoot tail `(lp, hi + (lc - lo)]` AND the literal-0 restart
  `(0.0, lc]` whose `lo_inc` is `(lo == 0)` (685_033, 685_036). Windows
  may overshoot the domain — matching cpp, not clamped.
- **Valueless-key = 0.0**, exact-endpoint = to-key value, hold =
  from-value until the exact next instant, local time outside the key
  span clamps to end keys — all pinned (685_023/024/036).
- Non-finite `t`/`value`/`speed`/`prev`/`curr` trap rather than corrupt
  ordering; `domain` with `hi <= lo` returns `| err`.

## What was rejected

- **Generic element type** — `std/list` proves generic-by-name
  containers exist, but every ease is f64-valued; a `Track<T>`
  generalization has no second instantiation to justify it. Revisit
  when a non-f64 track appears.
- **Runtime closures for scripted ease** — not a Koru feature;
  `| scripted` payload + consumer transform is the surface.
- **Per-key loop/direction** — cpp puts loop on the animation, not the
  key; `clock` mirrors that.
