# Named asset imports

30 December 2026 · Koru `main@3484341c1` · koru-rive `master@5ccc5b415` · local edits · rive-cpp `ab31250`

The design calls for front ends to decode assets into ordinary, statically named Koru declarations.
Keep source locations for diagnostics. Let Koru check typed paths and calls,
and let each consumer select the declarations it needs.

## One file, two routers

In the [handwritten export sketch](../../koru-rive/probes/temporal/state_action_vm_sync.k),
the file stem names the module. Both artboards call their machine
`State Machine 1`. Both use `Router` for the layer. The
[consumer](../../koru-rive/probes/temporal/tests/router-order/input.k) distinguishes them by artboard.

- `app/state_action_vm_sync:state-enter.hsm.state-machine-1`
- `app/state_action_vm_sync:transition-end.hsm.state-machine-1`

Keep authored names and report both sites of an alias collision.
Share the Main schema. Isolate values, pending triggers and clocks per
artboard instance.

**Headless.** Compile store accessors, the HSM with its bindings and the
timeline sampler independently. Under `transition-end`, `store.main.go` queues
a trigger, `store.main.ready` reads without advancing and `timeline.mid`
samples properties without actions. In this [asset](../../koru-rive/rive-cpp/tests/unit_tests/assets/state_action_vm_sync.riv),
`mid` has no property keys. The 100 ms mix belongs to the transition.
Require emitted code and link inputs to be free of renderer dependencies.

**Optional scene.** Bind those declarations to artboard properties at compile
time. Require one `scene.advance` to match one headless advance. Call
`artboard.draw` twice at fixed time. Require unchanged properties and identical
operations, then compare pixels with browser references.

## What the importer must keep

The [scene transform](../../koru-rive/spike3/index.kz#L6506) already extracts
machine graphs and [property tracks](../../koru-rive/spike3/index.kz#L6981).
The two writes here have the same destination and different owners.

```text
StateEnter     go → enter ready ─────────────────→ write Main.ready → guard → done
TransitionEnd  go → enter mid → finish 100 ms mix → write Main.ready → guard → done
```

Both writes are type 487. [Flags](../../koru-rive/rive-cpp/include/rive/animation/listener_action.hpp#L27)
at object offsets `0x12d` and `0x1fb` encode state start (4) and transition
end (3). The [extractor](../../koru-rive/rive/rive_core.zig#L2485) records a
write there only after a [type 114 listener](../../koru-rive/rive/rive_core.zig#L2412).
Neither action has one. Preserve the owner, occurrence and bound path when
generating the two calls. A marker on `mid` would also fire when traversing
that animation independently.

## Author the same pulse three ways

The [fixture generator](../tests/regression/600_STDLIB/685_TEMPORAL/685_015_named_asset_json_pulse/gen_pulse.py)
emits `pulse.weight` and `pulse.cross` for JSON and CSV. Interpolate
0, live peak, 0 at 0, 50, 100 ms. Crossing calls local print actions.
The [pulse sketch](../../koru-rive/probes/temporal/pulse.k) gives callers
the markers as effects instead.

| Front end | Explicit mapping |
| --- | --- |
| JSON | Bind time, unit, typed path, weight, curve and action. At 50 ms map the live peak and action `peak`, at 100 ms weight 0 and `complete`. |
| Spreadsheet | Map columns to those fields. Blank cells contribute no key or action. |
| Renoise tracker (proposed) | Follow pattern order and repeats. Map automation to weights and selected commands to actions. At 120 BPM and 10 lines per beat, offsets 0, 1, 2 match the keys. Carry fractional time across tempo changes. |

Preserve sparse keys, simultaneous action order and provenance through print,
edit and reimport. Retain unsupported input verbatim, flag incomplete declarations
and diagnose the source object, cell or pattern position. Reject unknown paths
and linear Boolean tracks.

## Evidence required for parity

Replace the handwritten router exports with declarations generated from the asset.
Keep callers unchanged. Compare every advance in all eight [schedules](../../koru-rive/probes/hsm/check.py)
with the [Rive observer](../../koru-rive/probes/hsm/reference.cpp), including zero steps and repeated triggers.
The [compact fixture](../../koru-rive/probes/temporal/tests/router-order/expected.txt) expects the following pairs.

| Advance | StateEnter / ready | TransitionEnd / ready |
| --- | --- | --- |
| Initial 0 ms | idle / false | idle / false |
| Queue both, advance 16 ms | done / true | mid / false, mix starts at zero |
| Another 96 ms | done / true | mid / false |
| Another 5 ms | done / true | done / true |

A fresh TransitionEnd instance starts `idle false`. In the separate 16 ms
replay (idle = 0, mid = 1, done = 2), require `2 1 1 0` at ticks 1 and 7, then `2 1 2 1` at tick 8.
Reject completion at tick 7 from counting the trigger interval. Publish entry
and end writes before the next [guard](../../koru-rive/rive-cpp/tests/unit_tests/runtime/state_machine_action_vm_sync_test.cpp)
in the same advance or the affected board returns to idle with ready true.

Also compare one 100 ms step with 20 + 80 ms **after** activation.
The [tracker](../koru_std/tracker.kz#L794) crosses 100 in both.
Reproducing [Rive's single-precision arithmetic](../../koru-rive/rive-cpp/src/animation/state_machine_instance.cpp#L229)
gives phase 1 and 0.99999994 respectively. Check the state and bit at
100 and 101 ms in both players before equating mix completion with a deadline.

- For each pulse source, sample 25 ms with peaks 8 then 4 and expect 4 then 2.
  Seek from 100 back to 50 with peak 8 and expect 0 then 8 without effects.
  Traversing (0, 110] once or via 50, 50, 110 must deliver `peak`, `complete` once each.
  The [watch consumer](../../koru-rive/probes/temporal/tests/marker-to-machine/input.k)
  expects `idle`, `marker peak`, `done` on a zero-time trigger advance.
- For [interruption](../../koru-rive/probes/hsm/check_reversal.py), compare all three properties
  after every step within 0.0002. At upstream tick 16, advance the outgoing
  mix before reversing. The [plain box](../../koru-rive/probes/hsm/reversal.kz)
  should turn at x = 150, neither the previous 141.33334 nor the endpoint 280.

**Checked here.** Inspected the asset, source and tests, calculated phase,
and regenerated [JSON](../tests/regression/600_STDLIB/685_TEMPORAL/685_015_named_asset_json_pulse/input.k)
and [CSV](../tests/regression/600_STDLIB/685_TEMPORAL/685_017_named_asset_sheet_pulse/input.k)
output byte-for-byte against each fixture. No builds or runtime replays.
The harness uses [handwritten Koru](../../koru-rive/probes/hsm/router.k).
The [Koru replay](../tests/regression/600_STDLIB/685_TEMPORAL/685_020_hsm_tracker_reaction/input.kz)
adds a synthetic ramp and exercises one activation. [Generated name resolution](../todo/todo.temporal.kz#L113),
behavioral parity, rendering and cost remain open. Defer public naming,
lifetime policy, editor integration and scheduling pending the [temporal checks](temporal.md).
