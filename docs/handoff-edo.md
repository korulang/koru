# Can Koru resolve an EDO and show the author why?

**Unmeasured** for the complete Koru resolver. The reference behavior below ran on 2026-12-18. The two Koru store checks establish individual operations only. No compiler blocker has been demonstrated.

| Checkout | Branch and HEAD | Relevant working files |
|---|---|---|
| Koru | `recwar/collapse-land` · `7057ef13da7ec0157b3ac5da1b9aac3868425a6a` | Local compiler in `zig-out/bin/koruc`. Concurrent compiler work. |
| Armored Rail | `main` · `25d77b735b9961c5e71c919a0117ebea71bab04d` | Dirty First Contact mission and test, Git blob IDs `b97567b99f73d4e081ef43d6d46c8e109acc390f` and `131b8d76cda684702729c91e360a7a0c465e19c3`. |
| OGUN | `master` · `b812b91e8ef5047aca180fe8ac2a8bb7305ed261` | Dirty War Train source, blob `8aa92bce88d6464bb0a77c8b415f44ea792da1eb`. |

## Brief for the next session

Can an author draw two concurrent sequences, give their enclosing phase a way to interrupt both, and see the exact decision the running program made? Find the smallest ordinary Koru library that can answer that question. Start with the executable comparison below. Report the evidence before settling the public vocabulary, changing compiler contracts or porting the editor. The current proposal is **std/edo**. Its name and API are open.

EDO means **Equal Division of the Octave**. In Armored Rail an Octave is a campaign act. An EDO is a chapter whose tuning can change as players experience it. See the [origin](../../armored-rail/concepts/frag-8b1e0a.md) and [tuning notes](../../armored-rail/concepts/frag-5a0b22.md). Keep that identity. A library user should also be able to describe a workflow with no train, score or music.

## The case that should decide the design

[First Contact](../../armored-rail/scripts/missions/first_contact.gd#L229) builds its graph in code. The [visual editor](../../armored-rail/scripts/editor/edo_graph_editor.gd#L934) saves and loads the same EDOGraph resource type. These are two authoring routes. The mission below did not pass through the editor.

| Moment | Primary cursor | Hold track | Pursuit track | What must remain true |
|---|---|---|---|---|
| Enter the valley | siege | hold | upon_us | Both clocks can advance independently. |
| The behemoth closes first | siege | hold | upon_her | The escort has yet to begin. |
| The hold timer expires | siege | escort | upon_her | Both track roots have completed. Siege is still incomplete. |
| Harvester lost, one controller step later | empty | closed | closed | The losing outcome settles once at grade 0.4. |

**Completing a node and finishing its track are different events.** A resolver that stores only two completion bits can end the siege too soon. A resolver that always advances the primary cursor can remove the loss guard while the escort is still underway. The [original regression](../../armored-rail/tests/test_first_contact.gd#L590) catches the latter. The stronger probe below also puts both tracks past their roots.

The reference [steps a snapshot of track IDs before the primary cursor](../../armored-rail/scripts/edo/edo_controller.gd#L216). A newly opened track enters immediately and first steps on the next pass. [Descent](../../armored-rail/scripts/edo/edo_controller.gd#L375) advances within a track. [Explicit transitions](../../armored-rail/scripts/edo/edo_controller.gd#L534) take the first true guard in order and currently [deactivate the primary cursor](../../armored-rail/scripts/edo/edo_controller.gd#L640). [Completion checks](../../armored-rail/scripts/edo/edo_controller.gd#L852) consider live cursors and gating children. Preserve these distinctions in the comparison. Decide separately whether a public API makes local advance and phase exit explicit.

Two traps when reading the reference

- First Contact's header describes an early-entry bug. The [current leaf walk](../../armored-rail/scripts/edo/edo_controller.gd#L765) stops at an explicit completion condition. [Test the later beat](../../armored-rail/tests/test_edo_tracks.gd#L104) before adopting an old workaround.
- The editor exposes failure expressions. [Graph validation](../../armored-rail/scripts/edo/edo_graph.gd#L124) warns that the resolver ignores them. Loss here is an authored transition to a graded outcome. Keep unsupported fields visible in diagnostics.

## Smallest useful experiment

1. **Describe the graph once.** Give nodes, tracks and ordered edges durable IDs. Keep each run's cursors, timers, facts and completion flags separate from the definition. Start with the two tracks, their enclosing phase and both outcomes. Use the same resolver for a second graph with a changed guard or edge. A hand-coded sequence of mission-specific conditionals cannot establish reuse.
2. **Step it with recorded inputs.** Accept facts and an explicit clock. Record each active cursor, guard tested, winning edge, enter/exit action and settlement in execution order. Check when writes become visible within a step. Keep authored effects separate from the game code that stages them. [First Contact's activation handler](../../armored-rail/scripts/missions/first_contact.gd#L636) is the reference seam.
3. **Compare intermediate states.** Reproduce the table, a successful delivery, and a restart. Change the hold handoff to a phase exit and prove the comparison catches the missing loss guard. Exercise simultaneous true guards and a non-gating sibling. Record any unresolved ordering choices. No syntax proposal is needed to run this test.
4. **Give the editor something to inspect.** For one frame, join a runtime trace back to the authored graph by ID. Show why siege remains open after both roots complete. Change a guard in the authoring representation, reload or rebuild, and show that execution and the explanation change together. Preserve edge order and layout metadata on a round trip. A static diagram alone leaves the real-time question open.

Start with [reactive stores](../koru_std/store.kz) and inspect [pump](../koru_std/pump.kz) before adding a scheduler. Consider a borrowed run handle if it helps isolate two simultaneous runs. [Explain](../koru_std/explain.kz) reads the pre-analysis AST. [CCP](../koru_std/ccp.kz) observes runtime transitions. Neither check below establishes a mapping between semantic graph IDs and emitted calls. Measure that join. A library transform, interpreted graph and compiled graph remain design options. Establish one working path first.

## War Train as the second consumer

The [crossing](../../ogun/wartrain/main.k#L575) currently reaches the Shrike at 390 seconds. The [pressure controller](../../ogun/wartrain/main.k#L596) uses recent kills and damage. The [north boundary](../../ogun/wartrain/main.k#L948), [district](../../ogun/wartrain/main.k#L2666) and [authored Princess transmission](../../ogun/wartrain/main.k#L3044) are separate game concerns.

Proposed test for later integration: clearing a district opens its north exit. Holding position leaves the train in that district. Crossing the open exit advances exactly once, carries the consist and upgrades forward, and emits a district change and an authored radio cue. Verify a locked crossing, a paused upgrade choice and staying at the boundary for several frames. Let the game render the city and retain its existing input timing. Signal processing can supply facts such as sustained pressure. The graph owns the decision to advance.

Decide together what happens to parked cars, what counts as a clear, whether the boss clock spans districts, and whether a running graph may be edited in place. The number of districts and story beats remain open. Keep War Train source in Koru. No game changes are part of this handoff.

## Reproduce the checks

Run from the Armored Rail checkout with its configured Godot executable. The headless runner reported 30 First Contact and 15 track checks passing. Steam initialization and Sidetrack teardown logged errors in this environment. The additional local probe printed the two states below and passed. Save the GDScript block outside the checkout as `/tmp/overlap.gd`.

```sh
GODOT=/Applications/Godot.app/Contents/MacOS/Godot
"$GODOT" --headless -s scripts/testing/run_one.gd -- res://tests/test_first_contact.gd
"$GODOT" --headless -s scripts/testing/run_one.gd -- res://tests/test_edo_tracks.gd
"$GODOT" --headless -s scripts/testing/run_one.gd -- /tmp/overlap.gd
```

```gdscript
extends "res://tests/test_first_contact.gd"

func test_both_roots_complete_then_loss() -> void:
	_start_run()
	EDOState.set_value("range_locks", Mission.RANGE_TARGETS)
	_step()
	EDOState.set_value("zone_harvester_entered", true)
	EDOState.set_value("has_repair_kit", true)
	_step(2)
	EDOState.set_value("behemoth_close", true)
	_step()
	_age_timer("hold", Mission.HOLD_SECONDS + 1.0)
	_step(2)
	print("OVERLAP ",_sim.active_node_id, " ",_sim.track_cursors," ",_node(_sim.edo_graph, "hold").is_completed," ",_node(_sim.edo_graph, "upon_us").is_completed," ",_node(_sim.edo_graph, "siege").is_completed)
	assert_eq(_sim.track_cursors.get("hold",""), "escort")
	assert_eq(_sim.track_cursors.get("upon_us",""), "upon_her")
	assert_eq(_sim.active_node_id,"siege")
	assert_false(_node(_sim.edo_graph,"siege").is_completed)
	EDOState.set_value("harvester_lost", true)
	_step()
	print("SETTLED ",_sim.is_running, " ", _sim.active_node_id, " ",_sim.track_cursors," ",EDOState.get_counter("mission_grade"))
	assert_false(_sim.is_running)
	assert_eq(EDOState.get_counter("mission_grade"), 0.4)
	assert_true(_sim.track_cursors.is_empty())
	assert_eq(_sim.active_node_id,"")
```

```text
OVERLAP siege { "upon_us": "upon_her", "hold": "escort" } true true false
SETTLED false  {  } 0.4
```

The three booleans on OVERLAP are completion of hold, upon_us and siege, in that order. SETTLED prints running, primary cursor, track cursors and grade. The blank primary cursor is intentional.

From Koru, both existing fixtures below compiled and matched their expected output in scratch directories. The first reads another store in a guard. The second shows that a rule inserting into its own store does not automatically re-enter. Neither proves the EDO scheduling semantics. A search for `std/edo`, `statechart` and `EDOGraph` in docs, koru_std, tests/regression and concepts found no matches.

```sh
set -eu
root=$PWD
work=$(mktemp -d)
for src in tests/regression/600_STDLIB/690_STORE/690_259_* tests/regression/600_STDLIB/690_STORE/690_232_*; do
    run="$work/$(basename "$src")"
    mkdir "$run"
    cp "$src/input.k" "$src/expected.txt" "$run/"
    (cd "$run" && "$root/zig-out/bin/koruc" build input.k && ./a.out >out && diff -u expected.txt out)
done
```

Return the smallest runnable Koru example, the comparable trace, the deliberate mismatch it catches, and any compiler diagnostic with a minimal reproducer. Keep demonstrated facts separate from proposed language features.
