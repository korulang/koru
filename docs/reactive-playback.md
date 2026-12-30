# Reactive playback in a store

30 December 2026 · Koru main `29772833c658f9b7a28d6ed5b3ead6335838ee72` plus local edits

Share the timeline definition. Give each activation its own time origin, traversal cursor and lifetime. The observable result includes every reaction between writes. This note specifies a serial comparison for the [temporal plan](temporal.md) and its [open decisions](../todo/todo.temporal.kz). I traced source, assertions and existing local artifacts read-only. Build and runtime results below are prior observations, unmeasured in this review.

## Activation and settlement

In [492_001](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/input.kz), each frame supplies facts and time. The [phase runner](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/hsm.kz) stamps entry time on each cursor. After initialization it snapshots entry order, gives each live track at most one turn, then tests the parent if still running. Entry can immediately satisfy a leaf. Handoff queues the new beat behind existing tracks.

With pursuit already on `upon_her`, hold expires by 41 and enters `escort`. Both roots are complete, both children live, and the join waits. Repeating 41 keeps that state. Loss at 41 exits `upon_her`, then `escort`, then siege, settling once at 0.4. With home and loss together in the delivery case, the child wins. The [assertions](../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/post.sh) also catch premature delivery from hold and check each decision tap immediately precedes its action.

For playback, let state entry start Burning. Alternatively, turn a signal into an entry request on a rising edge. [Signal above](../koru_std/signal.kz#L5) tests strict greater-than. At threshold 5, inputs 4, 6, 6, 5, 6 request entry on samples 2 and 5. Keep the previous level and any filter history per entity. A signal can also supply position directly. Sampling or seeking alone fires nothing. Forward traversal over `(previous, current]` delivers markers at 50 and 100 once each for both 0 → 110 and 0 → 50 → 50 → 110.

Keep same-advance reactions explicit. The [router expectation](../../koru-rive/probes/temporal/tests/router-order/expected.txt) requires an entry action setting ready to enable done on the 16 ms trigger advance. The timed variant stays mid through another 96 ms and finishes after 5 more. The [marker case](../../koru-rive/probes/temporal/tests/marker-to-machine/input.k) expects idle → marker peak → done even with zero elapsed on the following decision. These are design targets. Recheck affected guards after actions, consume a trigger once per participating layer and diagnose a nonsettling zero-time cycle with its states and writes. General settlement policy remains open.

## Burning replay to require

Use a capacity store. For this replay, local ms = shared ms − entry ms at unit speed. [Delta](../koru_std/temporal.kz#L34) remembers a visit per site per thread, so interleaved rows cannot use it as their individual clocks. Start each row at zero damage. Replay the following writes left to right. Fire only on `old < 70 and new >= 70`.

| Shared ms | Entity at local ms → damage | Ordered observation |
| ---: | --- | --- |
| 0 | A enters at 0 → 60 | No crossing |
| 10 | A at 10 → 75 | A crosses once |
| 20 | A at 20 → 80 | No repeat |
| 25 | Heal A to 65 | A can cross again |
| 30 | A at 30 → 70, B enters at 0 → 60 | A crosses again |
| 40 | A at 40 → 70, B at 10 → 75 | Only B crosses |
| 41 | Take A, insert C into A’s freed handle slot, C enters at 0 → 60 | Cancel A once, B moves to A’s dense position |
| 50 | B at 20 → 80, C at 9 → 60 | Suppress A’s pending completion due now |
| 51 | C at 10 → 75 | Only C crosses |

[Removal](../koru_std/store.new.kz#L4027) preserves B’s handle and [reuse](../koru_std/store.new.kz#L2322) changes the generation. Validate pending work against the full handle and activation before accessing a row. A [stale write](../tests/regression/600_STDLIB/690_STORE/690_115_stale_row_handle_write_traps/input.k) traps. On restart, cancel the old activation even if the handle survives. Resume retains position. An overlapping spawn needs independent history and exactly one completion or cancellation. Storage layout remains open.

Start each entity with ready=false and clear it on healing. At each crossing, run two actions at the same instant in authored order. Set ready, then evaluate the guard. Require ready=true before the next write. The guard log must read A, A, B, C. If the first cancels playback, skip the second and settle once. [690_038](../tests/regression/600_STDLIB/690_STORE/690_038_store_plural_updated_delta/input.k) shows where to get the pair. The [write step](../koru_std/store.new.kz#L2748) captures old when requested, commits new and runs updated before field watches see the new value. A field watch alone receives no previous sample.

## Three distinct compiler cases

- **Watch → grid succeeded.** [690_409](../tests/regression/600_STDLIB/690_STORE/690_409_watch_grid_write/input.k) writes lanes 2, 0, 1. The generated watch writes `i + 1` before each read. The [check](../tests/regression/600_STDLIB/690_STORE/690_409_watch_grid_write/post.sh) expects `0 0 3`, `1 0 3`, `1 2 3`. The [capture check](../koru_std/store.watch.kz#L142) looks through grid index widening. Ambient `ctx` in either index or value still gets KORU161.
- **Effect → store is parked.** [690_332](../tests/regression/600_STDLIB/690_STORE/690_332_store_write_inside_custom_effect_arm/input.kz) omits the leading `~` on the embedded store declaration. The [recorded run](temporal.md#two-distinct-directions-to-verify) stopped at KORU161, unknown store `acc`. Restoring it in a temporary copy let pulses 2, 4, 6, 8, 10 accumulate to `sum 30` at done. The older site-fold diagnosis needs separate evidence.
- **Watch → effect failed.** In [watch-effect](../../koru-rive/probes/temporal/tests/watch-effect/input.k), 49 emits nothing and 50 should print [`marker 50` then `after`](../../koru-rive/probes/temporal/tests/watch-effect/expected.txt). The producer tests `current >= 50` only. The recorded Zig failure at `output_emitted.zig:602` is an unused local constant `__koru_result` bound to `crossing_event.handler` in the generated watch body. The [partition](../src/visitor_emitter.zig#L4052) moves the sole effect into a handler. The [discard check](../src/visitor_emitter.zig#L4361) still counts one original continuation, while [terminal selection](../src/visitor_emitter.zig#L4408) leaves zero consumers. A Koru regression and a control with a terminal arm that consumes the result remain open.

## Stripe equivalence

Fuse sampling, write and reaction only if every intermediate observation above survives. Healing invalidates a precomputed crossing deadline. Preserve [whole-pass dependencies](../tests/regression/600_STDLIB/690_STORE/690_201_stripe_dependent_rules_whole_passes/input.k) in order A1, A2, B1, B2 and [join before the tail](../koru_std/store.stripe.kz#L59).

Parallelize only after tracing reads, writes, borrows and lifetimes through watches, actions and guards. Prove disjointness or safe ordering, including two writers and dynamic indices that sometimes alias. Merge independent outputs in serial order only when delaying delivery cannot affect a later decision. Otherwise serialize. Different rates alone prove nothing. Compare the full trace and inspect emitted passes before claiming equivalence or a speedup.
